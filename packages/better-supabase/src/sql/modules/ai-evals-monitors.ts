import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { loadRecordUnguarded, requireTouched } from "../record-guard.ts";
import { lockTable, raise, serviceGrant, sha256HexSql } from "../shared.ts";

export const CALIBRATIONS = {
  id: "id",
  tenant: "tenant_id",
  scorer: "scorer",
  scorerHash: "scorer_hash",
  items: "items",
  agreed: "agreed",
  falsePasses: "false_passes",
  falseFails: "false_fails",
  agreement: "agreement_bps",
  createdAt: "created_at",
} as const;

export const MONITORS = {
  id: "id",
  tenant: "tenant_id",
  name: "name",
  agent: "agent_id",
  sample: "sample_bps",
  scorers: "scorers",
  alertBelow: "alert_below_bps",
  window: "window_size",
  enabled: "enabled",
  notified: "notified_status",
  createdAt: "created_at",
} as const;

export const MONITOR_SCORES = {
  monitor: "monitor_id",
  run: "run_id",
  scores: "scores",
  passed: "passed",
  error: "error",
  createdAt: "created_at",
} as const;

/** The fewest scores a health verdict rests on. */
const MIN_SCORES = 20;

/** How far back a monitor looks for runs it has not scored. */
const LOOKBACK = "interval '7 days'";

const rowJson = (
  columns: Readonly<Record<string, string>>,
  alias: string,
  col: (key: string) => string,
): string =>
  `jsonb_build_object(${Object.entries(columns)
    .map(([key, column]) => `'${column}', ${alias}.${col(key)}`)
    .join(", ")})`;

/**
 * Raises when an `llm_judge` in `scorers` has no calibration that meets
 * `requirement`, a JSON object with `minAgreementBps` and `minItems`. Only the
 * latest calibration of exactly this scorer counts, so a new rubric, threshold
 * or judge model needs a new one.
 */
export function requireCalibrationSql(
  ctx: BlockSqlContext,
  scorers: string,
  tenant: string,
  requirement: string,
): string {
  const c = (column: keyof typeof CALIBRATIONS): string =>
    ctx.col("calibrations", column);

  return `if ${requirement} is not null then
    if jsonb_typeof(${requirement}) <> 'object' or jsonb_typeof(${requirement} -> 'minAgreementBps') is distinct from 'number' then
      ${raise("calibration needs a minAgreementBps", "22023", "AI_EVAL_INVALID")}
    end if;
    if exists (
      select 1 from jsonb_array_elements(${scorers}) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k.${c("agreement")} as agreement, k.${c("items")} as labelled
          from ${ctx.table("calibrations")} k
          where k.${c("scorerHash")} = ${sha256HexSql("e.value::text")}
            and (k.${c("tenant")} is null or k.${c("tenant")} = ${tenant})
          order by k.${c("createdAt")} desc limit 1
        ) latest
        where latest.agreement >= (${requirement} ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((${requirement} ->> 'minItems')::numeric, ${MIN_SCORES})
      )
    ) then
      ${raise("An llm_judge scorer has no calibration that meets the requirement", "22023", "AI_EVAL_JUDGE_UNCALIBRATED")}
    end if;
  end if;`;
}

/** The text of a message's `parts`. */
type TextOf = (parts: string) => string;

/** Judge calibrations, and monitors that score a sample of production runs. */
export function evalMonitorsSql(ctx: BlockSqlContext, textOf: TextOf): string {
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);

  const c = (column: keyof typeof CALIBRATIONS): string =>
    ctx.col("calibrations", column);

  const m = (column: keyof typeof MONITORS): string =>
    ctx.col("monitors", column);

  const s = (column: keyof typeof MONITOR_SCORES): string =>
    ctx.col("monitorScores", column);

  const calibrations = ctx.table("calibrations");
  const monitors = ctx.table("monitors");
  const scores = ctx.table("monitorScores");
  const calibrationsName = ctx.tableName("calibrations").name;
  const monitorsName = ctx.tableName("monitors").name;
  const scoresName = ctx.tableName("monitorScores").name;

  const calibrationJson = rowJson(CALIBRATIONS, "v_row", (key) =>
    ctx.col("calibrations", key),
  );

  const monitorJson = (alias: string): string =>
    rowJson(MONITORS, alias, (key) => ctx.col("monitors", key));

  const noMonitor = (arg: string): string =>
    raise("No eval monitor %", "P0002", "AI_EVAL_MONITOR_NOT_FOUND", arg);

  return `-- How well a scorer agrees with people, one row per check. scorer_hash is the
-- hash of the whole scorer description, so a changed rubric, threshold or judge
-- model starts without one.
create table if not exists ${calibrations} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${id},
  ${c("scorer")} jsonb not null check (jsonb_typeof(${c("scorer")}) = 'object'),
  ${c("scorerHash")} text not null,
  ${c("items")} integer not null check (${c("items")} >= 1),
  ${c("agreed")} integer not null check (${c("agreed")} between 0 and ${c("items")}),
  ${c("falsePasses")} integer not null check (${c("falsePasses")} >= 0),
  ${c("falseFails")} integer not null check (${c("falseFails")} >= 0),
  ${c("agreement")} integer not null check (${c("agreement")} between 0 and 10000),
  ${c("createdAt")} timestamptz not null default now()
);
create index if not exists ${sqlIdent(`${calibrationsName}_scorer_idx`)} on ${calibrations} (${c("tenant")}, ${c("scorerHash")}, ${c("createdAt")} desc);
${lockTable(calibrations)}

-- A monitor scores sample_bps of the finished ai-chat runs. It keeps no prompt
-- and no answer: the run holds those, under that chat's own access and
-- retention.
create table if not exists ${monitors} (
  ${m("id")} uuid primary key default gen_random_uuid(),
  ${m("tenant")} ${id},
  ${m("name")} text not null check (${m("name")} ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'),
  ${m("agent")} text,
  ${m("sample")} integer not null check (${m("sample")} between 1 and 10000),
  ${m("scorers")} jsonb not null check (jsonb_typeof(${m("scorers")}) = 'array'),
  ${m("alertBelow")} integer check (${m("alertBelow")} between 1 and 10000),
  ${m("window")} integer not null default 100 check (${m("window")} between ${MIN_SCORES} and 1000),
  ${m("enabled")} boolean not null default true,
  ${m("notified")} text not null default 'ok' check (${m("notified")} in ('ok', 'failing')),
  ${m("createdAt")} timestamptz not null default now()
);
create unique index if not exists ${sqlIdent(`bsb_${monitorsName}_key`)} on ${monitors} ((coalesce(${m("tenant")}::text, '')), ${m("name")});
create index if not exists ${sqlIdent(`${monitorsName}_tenant_idx`)} on ${monitors} (${m("tenant")});
${lockTable(monitors)}

create table if not exists ${scores} (
  ${s("monitor")} uuid not null references ${monitors} (${m("id")}) on delete cascade,
  ${s("run")} uuid not null,
  ${s("scores")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${s("scores")}) = 'object'),
  ${s("passed")} boolean not null,
  ${s("error")} text,
  ${s("createdAt")} timestamptz not null default now(),
  primary key (${s("monitor")}, ${s("run")})
);
create index if not exists ${sqlIdent(`${scoresName}_recent_idx`)} on ${scores} (${s("monitor")}, ${s("createdAt")} desc);
${lockTable(scores)}

-- Stores how a scorer did against human labels. labels is an array of objects
-- with expected (the person's verdict) and actual (the scorer's).
create or replace function ${fn("record_eval_calibration")}(scorer jsonb, labels jsonb, tenant ${id} default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${calibrations}%rowtype;
  v_items integer;
  v_false_passes integer;
  v_false_fails integer;
begin
  if jsonb_typeof(record_eval_calibration.scorer) is distinct from 'object' or jsonb_typeof(record_eval_calibration.labels) is distinct from 'array' then
    ${raise("scorer must be a JSON object and labels a JSON array", "22023", "AI_EVAL_INVALID")}
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_eval_calibration.labels) e
    where jsonb_typeof(e.value -> 'expected') is distinct from 'boolean' or jsonb_typeof(e.value -> 'actual') is distinct from 'boolean'
  ) or jsonb_array_length(record_eval_calibration.labels) = 0 then
    ${raise("every label needs an expected and an actual verdict", "22023", "AI_EVAL_INVALID")}
  end if;
  select count(*),
    count(*) filter (where e.value -> 'actual' = 'true'::jsonb and e.value -> 'expected' = 'false'::jsonb),
    count(*) filter (where e.value -> 'actual' = 'false'::jsonb and e.value -> 'expected' = 'true'::jsonb)
  into v_items, v_false_passes, v_false_fails
  from jsonb_array_elements(record_eval_calibration.labels) e;
  insert into ${calibrations} (${c("tenant")}, ${c("scorer")}, ${c("scorerHash")}, ${c("items")}, ${c("agreed")}, ${c("falsePasses")}, ${c("falseFails")}, ${c("agreement")})
  values (record_eval_calibration.tenant, record_eval_calibration.scorer, ${sha256HexSql("record_eval_calibration.scorer::text")},
    v_items, v_items - v_false_passes - v_false_fails, v_false_passes, v_false_fails,
    floor((v_items - v_false_passes - v_false_fails) * 10000.0 / v_items)::integer)
  returning * into v_row;
  return ${calibrationJson};
end;
$$;
${serviceGrant(`${fn("record_eval_calibration")}(jsonb, jsonb, ${id})`)}

-- The latest calibration of exactly this scorer that a tenant may use: its own
-- or the system's. Null when there is none.
create or replace function ${fn("get_eval_calibration")}(scorer jsonb, tenant ${id} default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${calibrations}%rowtype;
begin
  ${loadRecordUnguarded(
    `select x.* into v_row from ${calibrations} x
  where x.${c("scorerHash")} = ${sha256HexSql("get_eval_calibration.scorer::text")}
    and (x.${c("tenant")} is null or x.${c("tenant")} = get_eval_calibration.tenant)
  order by x.${c("createdAt")} desc limit 1;`,
    "return null;",
    "row security",
  )}
  return ${calibrationJson};
end;
$$;
${serviceGrant(`${fn("get_eval_calibration")}(jsonb, ${id})`)}

-- Creates a monitor for a tenant's runs (every tenant's without one), or
-- changes the one with that name. A new threshold or scorer keeps its scores.
create or replace function ${fn("upsert_eval_monitor")}(name text, sample_bps integer, scorers jsonb, tenant ${id} default null, agent text default null, alert_below_bps integer default null, window_size integer default 100, enabled boolean default true, calibration jsonb default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${monitors}%rowtype;
begin
  if jsonb_typeof(upsert_eval_monitor.scorers) is distinct from 'array' or jsonb_array_length(upsert_eval_monitor.scorers) = 0 then
    ${raise("scorers must be a JSON array with a scorer", "22023", "AI_EVAL_INVALID")}
  end if;
  if exists (
    select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    ${raise("An llm_judge scorer needs a judgeModel", "22023", "AI_EVAL_JUDGE_INVALID")}
  end if;
  ${requireCalibrationSql(ctx, "upsert_eval_monitor.scorers", "upsert_eval_monitor.tenant", "upsert_eval_monitor.calibration")}
  insert into ${monitors} (${m("tenant")}, ${m("name")}, ${m("agent")}, ${m("sample")}, ${m("scorers")}, ${m("alertBelow")}, ${m("window")}, ${m("enabled")})
  values (upsert_eval_monitor.tenant, upsert_eval_monitor.name, upsert_eval_monitor.agent, upsert_eval_monitor.sample_bps, upsert_eval_monitor.scorers, upsert_eval_monitor.alert_below_bps, coalesce(upsert_eval_monitor.window_size, 100), coalesce(upsert_eval_monitor.enabled, true))
  on conflict ((coalesce(${m("tenant")}::text, '')), ${m("name")}) do update set
    ${m("agent")} = excluded.${m("agent")}, ${m("sample")} = excluded.${m("sample")}, ${m("scorers")} = excluded.${m("scorers")},
    ${m("alertBelow")} = excluded.${m("alertBelow")}, ${m("window")} = excluded.${m("window")}, ${m("enabled")} = excluded.${m("enabled")}
  returning * into v_row;
  return ${monitorJson("v_row")};
end;
$$;
${serviceGrant(`${fn("upsert_eval_monitor")}(text, integer, jsonb, ${id}, text, integer, integer, boolean, jsonb)`)}

create or replace function ${fn("get_eval_monitor")}(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${monitors}%rowtype;
begin
  ${loadRecordUnguarded(
    `select x.* into v_row from ${monitors} x where x.${m("id")} = get_eval_monitor.monitor;`,
    "return null;",
    "row security",
  )}
  return ${monitorJson("v_row")};
end;
$$;
${serviceGrant(`${fn("get_eval_monitor")}(uuid)`)}

-- A tenant's monitors (the system's without one), by name.
create or replace function ${fn("list_eval_monitors")}(tenant ${id} default null, max_rows integer default 200)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(${monitorJson("p")} order by p.${m("name")}, p.${m("id")}), '[]'::jsonb)
    from (
      select x.* from ${monitors} x
      where coalesce(x.${m("tenant")}::text, '') = coalesce(list_eval_monitors.tenant::text, '')
      order by x.${m("name")}, x.${m("id")}
      limit least(greatest(coalesce(list_eval_monitors.max_rows, 200), 1), 1000)
    ) p
  );
end;
$$;
${serviceGrant(`${fn("list_eval_monitors")}(${id}, integer)`)}
${samplesSql(ctx, textOf, noMonitor)}

-- Stores the scores of one run. A retry replaces them. The run passes when
-- there is no error and every scorer passed.
create or replace function ${fn("record_eval_monitor_score")}(monitor uuid, run uuid, scores jsonb default '{}'::jsonb, error text default null)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_scores jsonb := coalesce(record_eval_monitor_score.scores, '{}'::jsonb);
begin
  if not exists (select 1 from ${monitors} x where x.${m("id")} = record_eval_monitor_score.monitor) then
    ${noMonitor("record_eval_monitor_score.monitor")}
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    ${raise("scores must be a JSON object", "22023", "AI_EVAL_INVALID")}
  end if;
  insert into ${scores} (${s("monitor")}, ${s("run")}, ${s("scores")}, ${s("passed")}, ${s("error")})
  values (record_eval_monitor_score.monitor, record_eval_monitor_score.run, v_scores,
    record_eval_monitor_score.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_monitor_score.error)
  on conflict (${s("monitor")}, ${s("run")}) do update set
    ${s("scores")} = excluded.${s("scores")}, ${s("passed")} = excluded.${s("passed")}, ${s("error")} = excluded.${s("error")};
end;
$$;
${serviceGrant(`${fn("record_eval_monitor_score")}(uuid, uuid, jsonb, text)`)}

-- The pass rate over a monitor's latest window_size scored runs. A run whose
-- scoring failed counts as errored and not toward the rate. status is pending
-- below ${MIN_SCORES} scores, failing under alert_below_bps and ok otherwise.
create or replace function ${fn("get_eval_monitor_health")}(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_monitor ${monitors}%rowtype;
  v_scored integer;
  v_passed integer;
  v_errored integer;
  v_rate integer;
begin
  ${loadRecordUnguarded(
    `select x.* into v_monitor from ${monitors} x where x.${m("id")} = get_eval_monitor_health.monitor;`,
    noMonitor("get_eval_monitor_health.monitor"),
    "row security",
  )}
  select count(*) filter (where w.${s("error")} is null), count(*) filter (where w.${s("passed")}), count(*) filter (where w.${s("error")} is not null)
  into v_scored, v_passed, v_errored
  from (
    select x.* from ${scores} x where x.${s("monitor")} = v_monitor.${m("id")}
    order by x.${s("createdAt")} desc limit v_monitor.${m("window")}
  ) w;
  v_rate := case when v_scored > 0 then floor(v_passed * 10000.0 / v_scored)::integer end;
  return jsonb_build_object(
    'scored', v_scored,
    'passed', v_passed,
    'errored', v_errored,
    'pass_rate_bps', v_rate,
    'status', case
      when v_scored < ${MIN_SCORES} then 'pending'
      when v_monitor.${m("alertBelow")} is not null and v_rate < v_monitor.${m("alertBelow")} then 'failing'
      else 'ok' end,
    'notified_status', v_monitor.${m("notified")}
  );
end;
$$;
${serviceGrant(`${fn("get_eval_monitor_health")}(uuid)`)}

-- Records that people were told about a monitor's status, so a job that was
-- stopped before it could tell them tries again.
create or replace function ${fn("acknowledge_eval_monitor_status")}(monitor uuid, status text)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  if acknowledge_eval_monitor_status.status not in ('ok', 'failing') then
    ${raise("status must be ok or failing", "22023", "AI_EVAL_INVALID")}
  end if;
  ${requireTouched(
    `update ${monitors} x set ${m("notified")} = acknowledge_eval_monitor_status.status
  where x.${m("id")} = acknowledge_eval_monitor_status.monitor;`,
    noMonitor("acknowledge_eval_monitor_status.monitor"),
  )}
end;
$$;
${serviceGrant(`${fn("acknowledge_eval_monitor_status")}(uuid, text)`)}`;
}

/** The runs a monitor still has to score, when ai-chat can supply them. */
function samplesSql(
  ctx: BlockSqlContext,
  textOf: TextOf,
  noMonitor: (arg: string) => string,
): string {
  const name = ctx.fn("list_eval_monitor_samples");
  const signature = `${name}(monitor uuid, max_rows integer default 50)`;
  const grant = serviceGrant(`${name}(uuid, integer)`);
  const monitors = ctx.table("monitors");
  const scores = ctx.table("monitorScores");

  const m = (column: keyof typeof MONITORS): string =>
    ctx.col("monitors", column);

  const s = (column: keyof typeof MONITOR_SCORES): string =>
    ctx.col("monitorScores", column);

  const chat = ctx.installed("ai-chat") ? ctx.of("ai-chat") : undefined;

  if (chat === undefined || !chat.has("messages", "parent")) {
    return `
-- Needs the ai-chat block with the parent of each message.
create or replace function ${signature}
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  ${raise("list_eval_monitor_samples needs the ai-chat block", "55000", "AI_EVAL_MONITOR_UNAVAILABLE")}
end;
$$;
${grant}`;
  }

  const r = (column: string): string => chat.col("runs", column);
  const g = (column: string): string => chat.col("messages", column);

  const tenant = chat.has("runs", "tenant")
    ? `(v_monitor.${m("tenant")} is null or x.${r("tenant")} = v_monitor.${m("tenant")})`
    : `v_monitor.${m("tenant")} is null`;

  const agent = chat.has("runs", "agent")
    ? `(v_monitor.${m("agent")} is null or x.${r("agent")}::text = v_monitor.${m("agent")})`
    : `v_monitor.${m("agent")} is null`;

  return `
-- The completed ai-chat runs an enabled monitor still has to score, oldest
-- first, with the question and the answer. Which runs are in the sample depends
-- on the monitor and the run alone, so a retry picks the same ones. Runs from
-- before the monitor, or that ended over 7 days ago, are left out, and so are
-- those of temporary chats, which are not kept.
create or replace function ${signature}
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_monitor ${monitors}%rowtype;
begin
  ${loadRecordUnguarded(
    `select x.* into v_monitor from ${monitors} x where x.${m("id")} = list_eval_monitor_samples.monitor;`,
    noMonitor("list_eval_monitor_samples.monitor"),
    "row security",
  )}
  if not v_monitor.${m("enabled")} then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'run_id', p.id, 'model', p.model, 'response_id', p.response_id, 'ended_at', p.ended_at, 'input', p.input, 'output', p.output
    ) order by p.ended_at, p.id), '[]'::jsonb)
    from (
      select x.${r("id")} as id, x.${r("model")} as model, ${chat.has("runs", "generation") ? `x.${r("generation")}` : "null::text"} as response_id, x.${r("endedAt")} as ended_at,
        ${textOf(`q.${g("parts")}`)} as input, ${textOf(`a.${g("parts")}`)} as output
      from ${chat.table("runs")} x
      join ${chat.table("chats")} c on c.${chat.col("chats", "id")} = x.${r("chat")} and not c.${chat.col("chats", "temporary")}
      join ${chat.table("messages")} a on a.${g("chat")} = x.${r("chat")} and a.${g("id")} = x.${r("message")}
      join ${chat.table("messages")} q on q.${g("chat")} = a.${g("chat")} and q.${g("id")} = a.${g("parent")}
      where x.${r("status")} = 'completed'
        and x.${r("startedAt")} >= v_monitor.${m("createdAt")} and x.${r("endedAt")} >= now() - ${LOOKBACK}
        and ${tenant}
        and ${agent}
        and ('x' || substr(md5(v_monitor.${m("id")}::text || ':' || x.${r("id")}::text), 1, 7))::bit(28)::integer % 10000 < v_monitor.${m("sample")}
        and ${textOf(`a.${g("parts")}`)} is not null
        and not exists (select 1 from ${scores} y where y.${s("monitor")} = v_monitor.${m("id")} and y.${s("run")} = x.${r("id")})
      order by x.${r("endedAt")}, x.${r("id")}
      limit least(greatest(coalesce(list_eval_monitor_samples.max_rows, 50), 1), 500)
    ) p
  );
end;
$$;
${grant}`;
}
