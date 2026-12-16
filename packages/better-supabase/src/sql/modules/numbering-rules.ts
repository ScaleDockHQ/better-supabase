import type { BlockSqlContext } from "../context.ts";
import type { SequenceEntity } from "./numbering-entities.ts";

import { sqlString } from "../../core/template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import { fail, lockTable, serviceGrant } from "../shared.ts";

/** The rules table: priority-ordered filters and patterns per entity. */
export function rulesTable(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const table = ctx.table("rules");
  const c = (key: string): string => ctx.col("rules", key);

  return `
-- Numbering rules: per tenant and entity, the first enabled rule by priority
-- whose scope (legal entity) and conditions match the row picks the pattern.
-- Every rule keeps its own gapless counters, per legal entity and period.
create table if not exists ${table} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("entity")} text not null,
  ${c("priority")} integer not null check (${c("priority")} between 0 and 1000000),
  ${c("name")} text not null default '',
  -- The legal entity (its id as text; '' is the default entity). Null matches every entity.
  ${c("scope")} text,
  -- Column values the row must hold, as a jsonb object: {"currency": "EUR"}.
  ${c("conditions")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${c("conditions")}) = 'object'),
  ${c("format")} text not null,
  ${c("period")} text not null default 'format' check (${c("period")} in ('none', 'year', 'month', 'format')),
  ${c("enabled")} boolean not null default true,
  ${c("createdAt")} timestamptz not null default now(),
  ${c("updatedAt")} timestamptz not null default now(),
  unique (${c("tenant")}, ${c("entity")}, ${c("priority")})
);
${lockTable(table)}`;
}

/**
 * `put_number_rule`, `delete_number_rule`, `number_rule_for` and
 * `next_rule_number`. A rule's counter lives in `number_sequences` under the
 * series key `rule:<id>:<legal entity>` plus the field values its pattern uses,
 * so it is gapless in the caller's transaction like every other series.
 */
export function rulesFunctions(
  ctx: BlockSqlContext,
  items: readonly SequenceEntity[],
): string {
  if (!ctx.manages) {
    return "";
  }

  const rules = ctx.table("rules");
  const c = (key: string): string => ctx.col("rules", key);
  const table = ctx.table("sequences");
  const tenant = ctx.col("sequences", "tenant");
  const entityCol = ctx.col("sequences", "entity");
  const scopeCol = ctx.col("sequences", "scope");
  const period = ctx.col("sequences", "period");
  const last = ctx.col("sequences", "lastNumber");
  const updatedAt = ctx.col("sequences", "updatedAt");
  const put = ctx.fn("put_number_rule");
  const del = ctx.fn("delete_number_rule");
  const match = ctx.fn("number_rule_for");
  const next = ctx.fn("next_rule_number");

  const names = items
    .filter((item) => item.rules)
    .map((item) => sqlString(item.name));

  const known =
    names.length === 0
      ? "false"
      : `p_entity is not null and p_entity in (${names.join(", ")})`;

  return `
-- The first enabled rule of the tenant and entity, by priority, that matches
-- the legal entity scope and the row (as jsonb). Returns the pattern with its
-- {field:name} placeholders filled, the counter's series key and the period.
-- No row: no rule matches, and the entity's own format applies.
create or replace function ${match}(p_tenant ${ctx.idType}, p_entity text, p_scope text, p_at timestamptz, p_row jsonb)
returns table (rule_id uuid, rule_format text, rule_series text, rule_period text)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_rule record;
  v_format text;
  v_key text;
  v_value text;
  v_values text := '';
begin
  ${loadRecordUnguarded(
    `select r.${c("id")} as id, r.${c("format")} as format, r.${c("period")} as period
  into v_rule
  from ${rules} r
  where r.${c("tenant")} = p_tenant
    and r.${c("entity")} = ${ctx.cast("rules", "entity", "p_entity")}
    and r.${c("enabled")}
    and (r.${c("scope")} is null or r.${c("scope")} = coalesce(p_scope, ''))
    and p_row @> r.${c("conditions")}
  order by r.${c("priority")}, r.${c("id")}
  limit 1;`,
    "return;",
    "service caller",
  )}
  v_format := v_rule.format;
  for v_key in select (regexp_matches(v_rule.format, '\\{field:([a-z_][a-z0-9_]*)\\}', 'g'))[1] loop
    v_value := p_row ->> v_key;
    if v_value is null or v_value = '' or v_value ~ '[{}]' then
      ${fail("NUMBER_RULE_FIELD_INVALID", "a field the number pattern uses is empty or holds a brace", "22023")}
    end if;
    v_format := replace(v_format, '{field:' || v_key || '}', v_value);
    v_values := v_values || chr(31) || v_value;
  end loop;
  return query select
    v_rule.id,
    v_format,
    'rule:' || v_rule.id::text || ':' || coalesce(p_scope, '') || v_values,
    case v_rule.period
      when 'none' then ''
      when 'year' then to_char(p_at at time zone 'utc', 'YYYY')
      when 'month' then to_char(p_at at time zone 'utc', 'YYYY-MM')
      else better_supabase.number_format_period(v_rule.format, p_at)
    end;
end;
$$;
${serviceGrant(`${match}(${ctx.idType}, text, text, timestamptz, jsonb)`)}

-- The next number of a rule's counter: the same lock-then-increment as
-- next_number, so it is gapless in the caller's transaction and a rollback
-- releases the number. Called by the numbering trigger, service role only.
create or replace function ${next}(p_tenant ${ctx.idType}, p_entity text, p_series text, p_period text)
returns bigint
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_n bigint;
begin
  if not (better_supabase.actor_may_write()) then
    ${fail("ACTOR_READ_ONLY", "This session is read-only")}
  end if;
  ${ctx.hook("before_number_assign", [
    [ctx.idType, "p_tenant"],
    ["text", "p_entity"],
    ["text", "p_period"],
  ])}
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_tenant::text || ':' || p_entity || ':' || p_series || ':' || p_period, 0));
  insert into ${table} (${tenant}, ${entityCol}, ${scopeCol}, ${period}, ${last})
  values (p_tenant, ${ctx.cast("sequences", "entity", "p_entity")}, p_series, p_period, 1)
  on conflict (${tenant}, ${entityCol}, ${scopeCol}, ${period})
  do update set ${last} = ${table}.${last} + 1, ${updatedAt} = now()
  returning ${last} into v_n;
  ${ctx.record({
    type: "number.assigned",
    payload: `jsonb_build_object('organizationId', p_tenant, 'entity', p_entity, 'period', p_period, 'number', v_n)`,
    subject: `'number-sequences/' || p_entity`,
    tenant: "p_tenant",
    audit: {
      category: "data",
      targetType: "number_sequence",
      recordId: "p_entity",
      summary: `'assigned ' || v_n::text`,
    },
  })}
  ${ctx.hook("after_number_assign", [
    [ctx.idType, "p_tenant"],
    ["text", "p_entity"],
    ["bigint", "v_n"],
  ])}
  return v_n;
end;
$$;
${serviceGrant(`${next}(${ctx.idType}, text, text, text)`)}

-- Creates or replaces the rule at (tenant, entity, priority). The pattern
-- takes {YYYY}, {YY}, {MM}, {DD}, a run of # for the counter (#####) and
-- {field:column} for a column of the row; {n:5} and the lowercase date tokens
-- of the entity formats work too. Exactly one counter is required.
create or replace function ${put}(
  p_tenant ${ctx.idType},
  p_entity text,
  p_priority integer,
  p_format text,
  p_scope text default null,
  p_conditions jsonb default '{}'::jsonb,
  p_period text default 'format',
  p_name text default '',
  p_enabled boolean default true
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_format text := coalesce(p_format, '');
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    ${fail("ACTOR_READ_ONLY", "This session is read-only")}
  end if;
  if not (${known}) then
    ${fail("NUMBER_ENTITY_UNKNOWN", "this sequence does not take rules", "22023")}
  end if;
  v_format := replace(replace(replace(replace(v_format, '{YYYY}', '{yyyy}'), '{YY}', '{yy}'), '{MM}', '{mm}'), '{DD}', '{dd}');
  while v_format ~ '#' loop
    v_format := regexp_replace(v_format, '#+', '{n:' || length((regexp_match(v_format, '#+'))[1]) || '}');
  end loop;
  if length(v_format) not between 1 and 80
    or (select count(*) from regexp_matches(v_format, '\\{n(:[0-9]+)?\\}', 'g')) <> 1 then
    ${fail("NUMBER_RULE_INVALID", "a rule pattern is 1 to 80 characters with exactly one counter, such as INV-{YYYY}-#####", "22023")}
  end if;
  if p_priority is null or p_priority not between 0 and 1000000
    or coalesce(p_period, 'format') not in ('none', 'year', 'month', 'format')
    or jsonb_typeof(coalesce(p_conditions, '{}'::jsonb)) <> 'object' then
    ${fail("NUMBER_RULE_INVALID", "a rule needs a priority from 0 to 1000000, a period of none, year, month or format, and object conditions", "22023")}
  end if;
  insert into ${rules} (${c("tenant")}, ${c("entity")}, ${c("priority")}, ${c("name")}, ${c("scope")}, ${c("conditions")}, ${c("format")}, ${c("period")}, ${c("enabled")})
  values (p_tenant, ${ctx.cast("rules", "entity", "p_entity")}, p_priority, coalesce(p_name, ''), p_scope, coalesce(p_conditions, '{}'::jsonb), v_format, coalesce(p_period, 'format'), coalesce(p_enabled, true))
  on conflict (${c("tenant")}, ${c("entity")}, ${c("priority")})
  do update set
    ${c("name")} = excluded.${c("name")},
    ${c("scope")} = excluded.${c("scope")},
    ${c("conditions")} = excluded.${c("conditions")},
    ${c("format")} = excluded.${c("format")},
    ${c("period")} = excluded.${c("period")},
    ${c("enabled")} = excluded.${c("enabled")},
    ${c("updatedAt")} = now()
  returning ${c("id")} into v_id;
  return v_id;
end;
$$;
${serviceGrant(`${put}(${ctx.idType}, text, integer, text, text, jsonb, text, text, boolean)`)}

-- Deletes the rule at (tenant, entity, priority). Its counters stay in
-- number_sequences, so a rule put back at that priority never reuses a number.
create or replace function ${del}(p_tenant ${ctx.idType}, p_entity text, p_priority integer)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    ${fail("ACTOR_READ_ONLY", "This session is read-only")}
  end if;
  delete from ${rules} r
  where r.${c("tenant")} = p_tenant
    and r.${c("entity")} = ${ctx.cast("rules", "entity", "p_entity")}
    and r.${c("priority")} = p_priority;
  return found;
end;
$$;
${serviceGrant(`${del}(${ctx.idType}, text, integer)`)}`;
}

/** The trigger step that numbers a row by its matching rule, if any. */
export function ruleStep(
  ctx: BlockSqlContext,
  item: SequenceEntity,
  parts: {
    readonly tenant: string;
    readonly scope: string;
    readonly column: string;
    readonly sequence: string | undefined;
  },
): string {
  if (!item.rules) {
    return "";
  }

  return `
  select * into v_rule from ${ctx.fn("number_rule_for")}(${parts.tenant}, ${sqlString(item.name)}, ${parts.scope}, v_at, to_jsonb(new));
  if found then
    v_n := ${ctx.fn("next_rule_number")}(${parts.tenant}, ${sqlString(item.name)}, v_rule.rule_series, v_rule.rule_period);
    new.${parts.column} := better_supabase.format_assigned_number(v_rule.rule_format, v_n, v_at);${
      parts.sequence === undefined
        ? ""
        : `
    new.${parts.sequence} := v_n;`
    }
    return new;
  end if;`;
}
