import type { SlaEvents } from "../../blocks/sla/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  fail,
  schemaPreamble,
  serviceGrant,
  userGrant,
  withExtraFields,
  writeExtraColumns,
} from "../shared.ts";
import { subjectInTenant, subjectTenant } from "../subject-check-sql.ts";
import { registryReadable } from "./attachments-app.ts";
import { asText, lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";
import { bindingTrigger, bindings, businessHours } from "./sla-bindings.ts";
import { automationRules, calendarSql, holidaysSql } from "./sla-calendars.ts";
import { bpsUpgrade } from "./sla-upgrade.ts";
import { myWorkTenant } from "./subjects.ts";
import { taskType } from "./tasks.ts";

const CLOCK = [
  "organizationId",
  "clockId",
  "subjectType",
  "subjectId",
  "metric",
  "dueAt",
] as const;

const EVENTS: BlockSqlEvents<SlaEvents> = {
  "sla.warned": { subject: "sla-clocks", payload: [...CLOCK] },
  "sla.breached": { subject: "sla-clocks", payload: [...CLOCK] },
  "sla.completed": { subject: "sla-clocks", payload: [...CLOCK, "late"] },
  "sla.escalated": {
    subject: "sla-clocks",
    payload: [...CLOCK, "atBps", "action", "target", "result"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    sla_policy: {
      table: "policies",
      singular: "sla_policy",
      plural: "sla_policies",
      primary: true,
    },
    sla_calendar: {
      table: "calendars",
      singular: "sla_calendar",
      plural: "sla_calendars",
    },
  },
  events: EVENTS,
  hooks: [],
  options: ["businessHours"],
  tables: {
    policies: {
      name: "sla_policies",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        name: "name",
        priority: "priority",
        firstResponse: "first_response_minutes",
        nextResponse: "next_response_minutes",
        resolution: "resolution_minutes",
        warnAtBps: "warn_at_bps",
        businessHours: "business_hours",
        escalations: "escalations",
        criteria: "criteria",
        targets: "targets",
        calendar: "calendar_id",
        archivedAt: "archived_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
      optional: [
        "warnAtBps",
        "businessHours",
        "escalations",
        "criteria",
        "targets",
        "calendar",
        "archivedAt",
        "createdAt",
        "updatedAt",
      ],
    },
    calendars: {
      name: "sla_calendars",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        holidays: "holidays",
        timeZone: "time_zone",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    escalations: {
      name: "sla_escalations",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        clock: "clock_id",
        atBps: "at_bps",
        action: "action",
        target: "target",
        result: "result",
        firedAt: "fired_at",
      },
    },
    clocks: {
      name: "sla_clocks",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        policy: "policy_id",
        metric: "metric",
        startedAt: "started_at",
        dueAt: "due_at",
        pausedAt: "paused_at",
        pausedSeconds: "paused_seconds",
        warnedAt: "warned_at",
        breachedAt: "breached_at",
        failedAt: "failed_at",
        priority: "priority",
        metAt: "met_at",
        createdAt: "created_at",
      },
      optional: ["failedAt", "priority", "createdAt"],
      typed: ["metric"],
    },
  },
};

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const slaReadable = registryReadable(
    ctx,
    layout,
    "sla",
    "sla_subject_readable",
  );

  const keys = moduleOperations("sla");
  const read = ctx.permission("read", keys.read);
  const manage = ctx.permission("manage", keys.manage);
  const fn = (name: string): string => ctx.fn(name);
  const t = (table: string): string => ctx.table(table);
  const p = (column: string): string => ctx.col("policies", column);
  const k = (column: string): string => ctx.col("clocks", column);
  const e = (column: string): string => ctx.col("escalations", column);
  const c = (column: string): string => ctx.col("calendars", column);
  const hours = businessHours(ctx);
  const rules = automationRules(ctx);
  const service = "(auth.role() = 'service_role')";
  const policyHas = (column: string): boolean => ctx.has("policies", column);

  const metric = (row: string): string =>
    asText(ctx, "clocks", `${row}.${k("metric")}`);

  // Column `column` of policy row `row`, or `missing` when the app's table lacks it.
  const policy = (row: string, column: string, missing: string): string =>
    policyHas(column) ? `${row}.${p(column)}` : missing;

  const business = (row: string): string =>
    policy(row, "businessHours", "false");

  // The policy column definitions the table keeps.
  const policyColumns = (
    [
      ["id", () => "uuid primary key default gen_random_uuid()"],
      ["tenant", () => `${ctx.idType} not null`],
      ["subjectType", () => "text not null"],
      [
        "name",
        () => `text not null check (length(${p("name")}) between 1 and 200)`,
      ],
      ["priority", () => "text"],
      ["firstResponse", () => `integer check (${p("firstResponse")} > 0)`],
      ["nextResponse", () => `integer check (${p("nextResponse")} > 0)`],
      ["resolution", () => `integer check (${p("resolution")} > 0)`],
      [
        "warnAtBps",
        () =>
          `integer not null default 8000 check (${p("warnAtBps")} between 1 and 9999)`,
      ],
      ["businessHours", () => "boolean not null default false"],
      [
        "escalations",
        () =>
          `jsonb not null default '[]'::jsonb check (jsonb_typeof(${p("escalations")}) = 'array')`,
      ],
      [
        "criteria",
        () =>
          `jsonb check (${p("criteria")} is null or jsonb_typeof(${p("criteria")}) = 'object')`,
      ],
      [
        "targets",
        () =>
          `jsonb check (${p("targets")} is null or jsonb_typeof(${p("targets")}) = 'object')`,
      ],
      [
        "calendar",
        () =>
          `uuid references ${t("calendars")} (${c("id")}) on delete set null`,
      ],
      ["archivedAt", () => "timestamptz"],
      ["createdAt", () => "timestamptz not null default now()"],
      ["updatedAt", () => "timestamptz not null default now()"],
    ] as const
  )
    .filter(([logical]) => policyHas(logical))
    .map(([logical, definition]) => `${p(logical)} ${definition()}`);

  const unsupportedKeys: Readonly<Record<string, string>> = {
    warnAtBps: "warnAtBps",
    businessHours: "businessHours",
    escalations: "escalations",
    archived: "archivedAt",
    criteria: "criteria",
    targets: "targets",
    calendarId: "calendar",
  };

  const unsupported = Object.entries(unsupportedKeys)
    .filter(([, column]) => !policyHas(column))
    .map(([key]) => sqlString(key));

  const policySet = (
    [
      ["name", `coalesce(upsert_sla_policy.attrs ->> 'name', x.${p("name")})`],
      [
        "priority",
        `case when upsert_sla_policy.attrs ? 'priority' then upsert_sla_policy.attrs ->> 'priority' else x.${p("priority")} end`,
      ],
      [
        "firstResponse",
        `case when upsert_sla_policy.attrs ? 'firstResponseMinutes' then (upsert_sla_policy.attrs ->> 'firstResponseMinutes')::integer else x.${p("firstResponse")} end`,
      ],
      [
        "nextResponse",
        `case when upsert_sla_policy.attrs ? 'nextResponseMinutes' then (upsert_sla_policy.attrs ->> 'nextResponseMinutes')::integer else x.${p("nextResponse")} end`,
      ],
      [
        "resolution",
        `case when upsert_sla_policy.attrs ? 'resolutionMinutes' then (upsert_sla_policy.attrs ->> 'resolutionMinutes')::integer else x.${p("resolution")} end`,
      ],
      [
        "warnAtBps",
        () =>
          `coalesce((upsert_sla_policy.attrs ->> 'warnAtBps')::integer, x.${p("warnAtBps")})`,
      ],
      [
        "businessHours",
        () =>
          `coalesce((upsert_sla_policy.attrs ->> 'businessHours')::boolean, x.${p("businessHours")})`,
      ],
      [
        "escalations",
        () =>
          `case when upsert_sla_policy.attrs ? 'escalations' then coalesce(nullif(upsert_sla_policy.attrs -> 'escalations', 'null'::jsonb), '[]'::jsonb) else x.${p("escalations")} end`,
      ],
      [
        "criteria",
        () =>
          `case when upsert_sla_policy.attrs ? 'criteria' then nullif(upsert_sla_policy.attrs -> 'criteria', 'null'::jsonb) else x.${p("criteria")} end`,
      ],
      [
        "targets",
        () =>
          `case when upsert_sla_policy.attrs ? 'targets' then nullif(upsert_sla_policy.attrs -> 'targets', 'null'::jsonb) else x.${p("targets")} end`,
      ],
      [
        "calendar",
        () =>
          `case when upsert_sla_policy.attrs ? 'calendarId' then nullif(upsert_sla_policy.attrs ->> 'calendarId', '')::uuid else x.${p("calendar")} end`,
      ],
      [
        "archivedAt",
        () =>
          `case when coalesce((upsert_sla_policy.attrs ->> 'archived')::boolean, false) then coalesce(x.${p("archivedAt")}, now()) else x.${p("archivedAt")} end`,
      ],
      ["updatedAt", () => "now()"],
    ] as const
  )
    .filter(([logical]) => policyHas(logical))
    .map(
      ([logical, value]) =>
        `${p(logical)} = ${typeof value === "string" ? value : value()}`,
    );

  const policyInsert = (
    [
      ["tenant", "upsert_sla_policy.tenant"],
      ["subjectType", "upsert_sla_policy.attrs ->> 'subjectType'"],
      ["name", "upsert_sla_policy.attrs ->> 'name'"],
      ["priority", "upsert_sla_policy.attrs ->> 'priority'"],
      [
        "firstResponse",
        "(upsert_sla_policy.attrs ->> 'firstResponseMinutes')::integer",
      ],
      [
        "nextResponse",
        "(upsert_sla_policy.attrs ->> 'nextResponseMinutes')::integer",
      ],
      [
        "resolution",
        "(upsert_sla_policy.attrs ->> 'resolutionMinutes')::integer",
      ],
      [
        "warnAtBps",
        "coalesce((upsert_sla_policy.attrs ->> 'warnAtBps')::integer, 8000)",
      ],
      [
        "businessHours",
        "coalesce((upsert_sla_policy.attrs ->> 'businessHours')::boolean, false)",
      ],
      [
        "escalations",
        "coalesce(nullif(upsert_sla_policy.attrs -> 'escalations', 'null'::jsonb), '[]'::jsonb)",
      ],
      [
        "criteria",
        "nullif(upsert_sla_policy.attrs -> 'criteria', 'null'::jsonb)",
      ],
      [
        "targets",
        "nullif(upsert_sla_policy.attrs -> 'targets', 'null'::jsonb)",
      ],
      [
        "calendar",
        "nullif(upsert_sla_policy.attrs ->> 'calendarId', '')::uuid",
      ],
    ] as const
  ).filter(([logical]) => policyHas(logical));

  // The holiday dates of a policy row's calendar, for the due time.
  const holidays = (row: string): string =>
    `${fn("sla_holidays")}(${policy(row, "calendar", "null::uuid")})`;

  // The time zone of a policy row's calendar, or null for the configured one.
  const zone = (row: string): string =>
    `${fn("sla_time_zone")}(${policy(row, "calendar", "null::uuid")})`;

  // The due time of a clock of `minutes` working minutes from `start` under a policy row.
  const due = (row: string, start: string, minutes: string): string =>
    `${fn("sla_due_at")}(${start}, ${minutes}, ${business(row)}, ${holidays(row)}, ${zone(row)})`;

  // The minutes a policy sets for `metric`: its per-priority target, else its own.
  const target = (row: string, metric: string, priority: string): string => {
    const own = `case ${metric} when 'first_response' then ${row}.${p("firstResponse")} when 'next_response' then ${row}.${p("nextResponse")} else ${row}.${p("resolution")} end`;

    return policyHas("targets")
      ? `coalesce(case when ${priority} is not null then nullif(${row}.${p("targets")} -> ${priority} ->> (case ${metric} when 'first_response' then 'firstResponseMinutes' when 'next_response' then 'nextResponseMinutes' else 'resolutionMinutes' end), '')::integer end, ${own})`
      : own;
  };

  // One catch-all policy per type and priority; policies with criteria stack.
  const matchWhere = [
    policyHas("archivedAt") ? `${p("archivedAt")} is null` : "",
    policyHas("criteria") ? `${p("criteria")} is null` : "",
  ]
    .filter((part) => part !== "")
    .join(" and ");

  const clockOrder = ctx.has("clocks", "createdAt")
    ? k("createdAt")
    : k("startedAt");

  const record = (type: string, extra = ""): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_clock.${k("tenant")}, 'clockId', v_clock.${k("id")}, 'subjectType', v_clock.${k("subjectType")}, 'subjectId', v_clock.${k("subjectId")}, 'metric', v_clock.${k("metric")}, 'dueAt', v_clock.${k("dueAt")}${extra})`,
      subject: `'sla-clocks/' || v_clock.${k("id")}::text`,
      tenant: `v_clock.${k("tenant")}::text`,
      audit: false,
    });

  const notify = (kind: string, step?: string): string =>
    ctx.installed("notifications")
      ? ctx.notify(
          `jsonb_build_object(
      'type', ${sqlString(`sla.${kind}`)},
      'tenant', v_clock.${k("tenant")},
      'subject_type', v_clock.${k("subjectType")},
      'subject_id', v_clock.${k("subjectId")},
      'summary', v_clock.${k("metric")} || ' ' || ${sqlString(kind)},
      'priority', ${step === undefined ? "'high'" : `case ${step}.action when 'page' then 'urgent' else 'high' end`},
      'key', ${sqlString(`sla.${kind}:`)} || v_clock.${k("id")}::text${step === undefined ? "" : ` || ':' || ${step}.at_bps::text || ':' || ${step}.action`},
      'data', jsonb_build_object('clockId', v_clock.${k("id")}, 'metric', v_clock.${k("metric")}, 'dueAt', v_clock.${k("dueAt")})
    )`,
          { indent: "      " },
        )
      : "";

  const list = bindings(ctx);

  const reassign = list
    .filter((binding) => binding.owner !== undefined)
    .map(
      (
        binding,
      ) => `if v_clock.${k("subjectType")} = ${sqlString(binding.subject.type)} then
        update ${binding.subject.qualified} x set ${sqlIdent(binding.owner ?? "")} = v_step.target::${ctx.idType}
        where x.${binding.subject.id}::text = v_clock.${k("subjectId")} and x.${sqlIdent(binding.owner ?? "")} is distinct from v_step.target::${ctx.idType};
        v_result := case when found then 'done' else 'unchanged' end;
      end if;`,
    )
    .join("\n      ");

  // The ladder: each step fires once per clock when its share of the time has passed.
  const ladder = policyHas("escalations")
    ? `  for v_step in
    select x.${k("id")} as clock_id, (s ->> 'atBps')::integer as at_bps, s ->> 'action' as action, nullif(s ->> 'target', '') as target
    from ${t("clocks")} x
    join ${t("policies")} y on y.${p("id")} = x.${k("policy")}
    cross join lateral jsonb_array_elements(y.${p("escalations")}) s
    where x.${k("metAt")} is null and x.${k("pausedAt")} is null
      and now() >= x.${k("startedAt")} + (x.${k("dueAt")} - x.${k("startedAt")}) * (s ->> 'atBps')::integer / 10000.0
      and not exists (
        select 1 from ${t("escalations")} f
        where f.${e("clock")} = x.${k("id")} and f.${e("atBps")} = (s ->> 'atBps')::integer and f.${e("action")} = s ->> 'action'
      )
    order by x.${k("id")}, (s ->> 'atBps')::integer
  loop
    select * into v_clock from ${t("clocks")} x where x.${k("id")} = v_step.clock_id;
    v_result := case v_step.action when 'reassign' then 'skipped' else 'sent' end;
    if v_step.action = 'reassign' then
      ${reassign === "" ? "null;" : reassign}
    end if;
    insert into ${t("escalations")} (${e("tenant")}, ${e("clock")}, ${e("atBps")}, ${e("action")}, ${e("target")}, ${e("result")})
    values (v_clock.${k("tenant")}, v_clock.${k("id")}, v_step.at_bps, v_step.action, v_step.target, v_result)
    on conflict do nothing;
    if found then
      ${record("sla.escalated", `, 'atBps', v_step.at_bps, 'action', v_step.action, 'target', v_step.target, 'result', v_result`)}
      ${notify("escalated", "v_step")}
      v_count := v_count + 1;
    end if;
  end loop;`
    : "";

  // The policy's extra columns: attrs.fields writes them, reads return them under fields.
  const extras = ctx.extraColumns("policies", ["fields"]);

  return `${schemaPreamble(ctx)}
-- Service levels on any record: response and resolution clocks from a
-- policy per record type and priority, in business hours, paused while the
-- record waits, with warnings and breaches recorded by a job.
${
  ctx.manages
    ? `${
        policyHas("calendar")
          ? `-- A holiday calendar: dates, as { on, name }, that business-hours clocks skip.
create table if not exists ${t("calendars")} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("name")} text not null check (length(${c("name")}) between 1 and 200),
  ${c("holidays")} jsonb not null default '[]'::jsonb check (jsonb_typeof(${c("holidays")}) = 'array'),
  -- The IANA zone its business hours and holidays are in; null uses
  -- blocks.sla.options.businessHours.timeZone.
  ${c("timeZone")} text check (${c("timeZone")} is null or length(${c("timeZone")}) between 1 and 64),
  ${c("createdAt")} timestamptz not null default now(),
  ${c("updatedAt")} timestamptz not null default now(),
  unique (${c("tenant")}, ${c("name")})
);
alter table ${t("calendars")} add column if not exists ${c("timeZone")} text check (${c("timeZone")} is null or length(${c("timeZone")}) between 1 and 64);
${lockModuleTable(ctx, "calendars", { read: true })}
${renderPolicy(makePolicy({ table: t("calendars"), name: ctx.naming.rename("sla_calendars_read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(c("tenant"), read) }), { target: t("calendars") })}

`
          : ""
      }create table if not exists ${t("policies")} (
  ${policyColumns.join(",\n  ")}
);
create unique index if not exists ${ctx.naming.rename("sla_policies_match_idx")} on ${t("policies")} (${p("tenant")}, ${p("subjectType")}, coalesce(${p("priority")}, ''))${matchWhere === "" ? "" : ` where ${matchWhere}`};
${policyHas("calendar") ? `create index if not exists ${ctx.naming.rename("sla_policies_calendar_idx")} on ${t("policies")} (${p("calendar")});\n` : ""}${lockModuleTable(ctx, "policies", { read: true })}
${renderPolicy(makePolicy({ table: t("policies"), name: ctx.naming.rename("sla_policies_read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(p("tenant"), read) }), { target: t("policies") })}

create table if not exists ${t("clocks")} (
  ${k("id")} uuid primary key default gen_random_uuid(),
  ${k("tenant")} ${ctx.idType} not null,
  ${k("subjectType")} text not null,
  ${k("subjectId")} text not null,
  ${k("policy")} uuid references ${t("policies")} (${p("id")}) on delete set null,
  ${k("metric")} text not null check (${k("metric")} in ('first_response', 'next_response', 'resolution')),
  ${k("startedAt")} timestamptz not null,
  ${k("dueAt")} timestamptz not null,
  ${k("pausedAt")} timestamptz,
  ${k("pausedSeconds")} integer not null default 0,
  ${k("warnedAt")} timestamptz,
  ${k("breachedAt")} timestamptz,${ctx.has("clocks", "failedAt") ? `\n  ${k("failedAt")} timestamptz,` : ""}${ctx.has("clocks", "priority") ? `\n  ${k("priority")} text,` : ""}
  ${k("metAt")} timestamptz${ctx.has("clocks", "createdAt") ? `,\n  ${k("createdAt")} timestamptz not null default now()` : ""}
);
create unique index if not exists sla_clocks_open_idx on ${t("clocks")} (${k("subjectType")}, ${k("subjectId")}, ${k("metric")}) where ${k("metAt")} is null;
create index if not exists sla_clocks_due_idx on ${t("clocks")} (${k("dueAt")}) where ${k("metAt")} is null and ${k("pausedAt")} is null;
create index if not exists sla_clocks_policy_idx on ${t("clocks")} (${k("policy")});
${lockModuleTable(ctx, "clocks", { read: true })}
${
  policyHas("escalations")
    ? `
-- One row per fired ladder step, so a step runs once per clock.
create table if not exists ${t("escalations")} (
  ${e("id")} uuid primary key default gen_random_uuid(),
  ${e("tenant")} ${ctx.idType} not null,
  ${e("clock")} uuid not null references ${t("clocks")} (${k("id")}) on delete cascade,
  ${e("atBps")} integer not null,
  ${e("action")} text not null check (${e("action")} in ('notify', 'reassign', 'page')),
  ${e("target")} text,
  ${e("result")} text not null,
  ${e("firedAt")} timestamptz not null default now(),
  unique (${e("clock")}, ${e("atBps")}, ${e("action")})
);
${lockModuleTable(ctx, "escalations", { read: true })}
${renderPolicy(makePolicy({ table: t("escalations"), name: "sla_escalations_read", command: "select", roles: ["authenticated"], using: ctx.scope.check(e("tenant"), read) }), { target: t("escalations") })}
`
    : ""
}
${slaReadable.sql}${renderPolicy(makePolicy({ table: t("clocks"), name: "sla_clocks_read", command: "select", roles: ["authenticated"], using: `${ctx.scope.check(k("tenant"), read)} and ${slaReadable.using({ type: `${t("clocks")}.${k("subjectType")}`, id: `${t("clocks")}.${k("subjectId")}`, tenant: `${t("clocks")}.${k("tenant")}` })}` }), { target: t("clocks") })}
`
    : ""
}
-- The time minutes of working time after start: business hours on the
-- configured weekdays in time_zone (a calendar's zone, else the configured
-- one), skipping the holidays (dates in that zone), or plain minutes.
drop function if exists ${fn("sla_due_at")}(timestamptz, integer, boolean, date[]);
create or replace function ${fn("sla_due_at")}(start timestamptz, minutes integer, business boolean, holidays date[] default null, time_zone text default null)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  v_zone text := coalesce(sla_due_at.time_zone, ${sqlString(hours.timeZone)});
  v_left integer := sla_due_at.minutes;
  v_local timestamp := sla_due_at.start at time zone v_zone;
  v_open timestamp;
  v_close timestamp;
  v_take integer;
begin
  if not sla_due_at.business then
    return sla_due_at.start + make_interval(mins => sla_due_at.minutes);
  end if;
  for v_day in 0..400 loop
    v_open := date_trunc('day', v_local) + ${sqlString(hours.start)}::time;
    v_close := date_trunc('day', v_local) + ${sqlString(hours.end)}::time;
    if extract(isodow from v_local)::integer = any (${sqlString(`{${hours.days.join(",")}}`)}::integer[])
      and not (v_local::date = any (coalesce(sla_due_at.holidays, '{}'::date[])))
      and v_local < v_close then
      v_local := greatest(v_local, v_open);
      v_take := least(v_left, (extract(epoch from v_close - v_local) / 60)::integer);
      v_local := v_local + make_interval(mins => v_take);
      v_left := v_left - v_take;
      if v_left <= 0 then
        return v_local at time zone v_zone;
      end if;
    end if;
    v_local := date_trunc('day', v_local) + interval '1 day';
  end loop;
  ${fail("SLA_HOURS_INVALID", "no business hours within 400 days", "22023")}
end;
$$;
revoke execute on function ${fn("sla_due_at")}(timestamptz, integer, boolean, date[], text) from public, anon;
grant execute on function ${fn("sla_due_at")}(timestamptz, integer, boolean, date[], text) to authenticated, service_role;

${holidaysSql(ctx)}

-- Creates or changes a policy: name, subjectType, priority (null for every
-- priority), firstResponseMinutes, nextResponseMinutes, resolutionMinutes,
-- warnAtBps, businessHours, archived, criteria (a filter tree over the
-- record type's rule fields; null matches every record), targets (minutes per
-- priority: { "urgent": { firstResponseMinutes, nextResponseMinutes,
-- resolutionMinutes } }) and calendarId (a holiday calendar).
create or replace function ${fn("upsert_sla_policy")}(tenant ${ctx.idType}, policy uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := upsert_sla_policy.policy;${rules === undefined ? "" : "\n  v_fields jsonb;\n  v_type text;"}
begin
  if not (${service} or ${ctx.scope.can("upsert_sla_policy.tenant", manage)}) then
    ${fail("SLA_FORBIDDEN", "not allowed to manage service levels")}
  end if;${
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
  }begin
    if v_id is null then
      insert into ${t("policies")} (${policyInsert.map(([logical]) => p(logical)).join(", ")})
      values (${policyInsert.map(([, value]) => value).join(", ")})
      returning ${p("id")} into v_id;
    else
      update ${t("policies")} x set
        ${policySet.join(",\n        ")}
      where x.${p("id")} = v_id and x.${p("tenant")} = upsert_sla_policy.tenant;
      if not found then
        ${fail("SLA_POLICY_NOT_FOUND", "policy not found", "P0002")}
      end if;
    end if;
  exception when unique_violation then
    ${fail("SLA_POLICY_TAKEN", "another active policy covers this record type and priority", "23505")}
  when check_violation or not_null_violation or invalid_text_representation then
    ${fail("SLA_POLICY_INVALID", "a policy needs a name, a record type and positive minutes", "22023")}
  end;${writeExtraColumns(t("policies"), extras, "(upsert_sla_policy.attrs -> 'fields')", `x.${p("id")} = v_id`)}
  return (select ${withExtraFields("to_jsonb(x)", "x", extras)} from ${t("policies")} x where x.${p("id")} = v_id);
end;
$$;
${userGrant(`${fn("upsert_sla_policy")}(${ctx.idType}, uuid, jsonb)`)}

${calendarSql(ctx, { read, manage, service })}- Starts a record's clocks from the policy for its type and priority (the
-- exact priority first, then the policy without one; among those the
-- policies with criteria first, in name order, the first whose criteria the
-- record meets). Starting again, as when the priority changes, recomputes
-- the due times of the open clocks from when they started.
create or replace function ${fn("start_sla_clocks")}(subject_type text, subject_id text, priority text, trusted boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant text := ${subjectTenant(ctx, "start_sla_clocks.subject_type", "start_sla_clocks.subject_id")};
  v_policy ${t("policies")};
  v_candidate ${t("policies")};
  v_metric text;
  v_minutes integer;${policyHas("criteria") && rules !== undefined ? "\n  v_fields jsonb;\n  v_row jsonb;" : ""}
begin
  if v_tenant is null then
    ${fail("SLA_SUBJECT_INVALID", "unknown record", "P0002")}
  end if;
  if not (start_sla_clocks.trusted and pg_trigger_depth() > 0) and not (${service} or ${subjectInTenant(ctx, "start_sla_clocks.subject_type", "start_sla_clocks.subject_id", "v_tenant")}) then
    ${fail("SLA_FORBIDDEN", "not allowed to start clocks on this record")}
  end if;
  for v_candidate in
    select * from ${t("policies")} x
    where x.${p("tenant")} = better_supabase.try_column_type(v_tenant, (null::${t("policies")}).${p("tenant")}) and x.${p("subjectType")} = start_sla_clocks.subject_type${policyHas("archivedAt") ? ` and x.${p("archivedAt")} is null` : ""}
      and (x.${p("priority")} = start_sla_clocks.priority or x.${p("priority")} is null)
    order by x.${p("priority")} nulls last${policyHas("criteria") ? `, (x.${p("criteria")} is null)` : ""}, x.${p("name")}, x.${p("id")}
  loop${
    policyHas("criteria") && rules !== undefined
      ? `
    if v_candidate.${p("criteria")} is not null then
      if v_row is null then
        v_row := ${fn("sla_subject_row")}(start_sla_clocks.subject_type, start_sla_clocks.subject_id);
        v_fields := ${rules.fn("rule_field_map")}(start_sla_clocks.subject_type);
      end if;
      if not ${rules.fn("rule_matches")}(v_candidate.${p("criteria")}, coalesce(v_row, '{}'::jsonb), v_fields, 'UTC', now()) then
        continue;
      end if;
    end if;`
      : ""
  }
    v_policy := v_candidate;
    exit;
  end loop;
  if v_policy.${p("id")} is null then
    return '[]'::jsonb;
  end if;
  foreach v_metric in array array['first_response', 'resolution'] loop
    v_minutes := ${target("v_policy", "v_metric", "start_sla_clocks.priority")};
    if v_minutes is null then
      continue;
    end if;
    update ${t("clocks")} x set ${k("policy")} = v_policy.${p("id")},${ctx.has("clocks", "priority") ? `\n      ${k("priority")} = start_sla_clocks.priority,` : ""}
      ${k("dueAt")} = ${due("v_policy", `x.${k("startedAt")}`, "v_minutes")} + make_interval(secs => x.${k("pausedSeconds")})
    where x.${k("subjectType")} = start_sla_clocks.subject_type and x.${k("subjectId")} = start_sla_clocks.subject_id
      and ${metric("x")} = v_metric and x.${k("metAt")} is null;
    if not found and not exists (
      select 1 from ${t("clocks")} x where x.${k("subjectType")} = start_sla_clocks.subject_type and x.${k("subjectId")} = start_sla_clocks.subject_id and ${metric("x")} = v_metric
    ) then
      insert into ${t("clocks")} (${k("tenant")}, ${k("subjectType")}, ${k("subjectId")}, ${k("policy")}, ${k("metric")}, ${k("startedAt")}, ${k("dueAt")}${ctx.has("clocks", "priority") ? `, ${k("priority")}` : ""})
      values (v_policy.${p("tenant")}, start_sla_clocks.subject_type, start_sla_clocks.subject_id, v_policy.${p("id")}, ${ctx.cast("clocks", "metric", "v_metric")}, now(),
        ${due("v_policy", "now()", "v_minutes")}${ctx.has("clocks", "priority") ? ", start_sla_clocks.priority" : ""});
    end if;
  end loop;
  return ${fn("sla_clocks_of")}(start_sla_clocks.subject_type, start_sla_clocks.subject_id);
end;
$$;
${userGrant(`${fn("start_sla_clocks")}(text, text, text, boolean)`)}

-- Moves a record's clocks: responded meets the response clock and starts
-- the next-response clock; resolved meets every open clock; reopened starts
-- a new resolution clock; paused and resumed stop and restart them, moving
-- the due times by the pause.
create or replace function ${fn("record_sla_event")}(subject_type text, subject_id text, event text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant text := ${subjectTenant(ctx, "record_sla_event.subject_type", "record_sla_event.subject_id")};
  v_clock ${t("clocks")};
  v_policy ${t("policies")};
  v_meet text[];
  v_late uuid[];
  v_fresh uuid[];
  v_priority text;
begin
  if v_tenant is null then
    ${fail("SLA_SUBJECT_INVALID", "unknown record", "P0002")}
  end if;
  if pg_trigger_depth() = 0 and not (${service} or ${subjectInTenant(ctx, "record_sla_event.subject_type", "record_sla_event.subject_id", "v_tenant")}) then
    ${fail("SLA_FORBIDDEN", "not allowed to move clocks on this record")}
  end if;
  case record_sla_event.event
    when 'responded' then v_meet := array['first_response', 'next_response'];
    when 'resolved' then v_meet := array['first_response', 'next_response', 'resolution'];
    when 'paused' then
      update ${t("clocks")} x set ${k("pausedAt")} = now()
      where x.${k("subjectType")} = record_sla_event.subject_type and x.${k("subjectId")} = record_sla_event.subject_id
        and x.${k("metAt")} is null and x.${k("pausedAt")} is null;
      return ${fn("sla_clocks_of")}(record_sla_event.subject_type, record_sla_event.subject_id);
    when 'resumed' then
      update ${t("clocks")} x set
        ${k("dueAt")} = x.${k("dueAt")} + (now() - x.${k("pausedAt")}),
        ${k("pausedSeconds")} = x.${k("pausedSeconds")} + extract(epoch from now() - x.${k("pausedAt")})::integer,
        ${k("pausedAt")} = null
      where x.${k("subjectType")} = record_sla_event.subject_type and x.${k("subjectId")} = record_sla_event.subject_id
        and x.${k("metAt")} is null and x.${k("pausedAt")} is not null;
      return ${fn("sla_clocks_of")}(record_sla_event.subject_type, record_sla_event.subject_id);
    when 'reopened' then v_meet := array[]::text[];
    else
      ${fail("SLA_EVENT_INVALID", "event is responded, resolved, reopened, paused or resumed", "22023")}
  end case;
  -- A clock met after its due time failed for good, even if no check saw it breach.
  select coalesce(array_agg(x.${k("id")}), '{}'), coalesce(array_agg(x.${k("id")}) filter (where x.${k("breachedAt")} is null), '{}') into v_late, v_fresh
  from ${t("clocks")} x
  where x.${k("subjectType")} = record_sla_event.subject_type and x.${k("subjectId")} = record_sla_event.subject_id
    and x.${k("metAt")} is null and ${metric("x")} = any (v_meet)
    and now() > x.${k("dueAt")} + coalesce(now() - x.${k("pausedAt")}, interval '0');
  for v_clock in
    update ${t("clocks")} x set ${k("metAt")} = now(), ${k("pausedAt")} = null,
      ${k("pausedSeconds")} = x.${k("pausedSeconds")} + coalesce(extract(epoch from now() - x.${k("pausedAt")})::integer, 0)${
        ctx.has("clocks", "failedAt")
          ? `,
      ${k("failedAt")} = case when x.${k("id")} = any (v_late) then coalesce(x.${k("failedAt")}, now()) else x.${k("failedAt")} end`
          : ""
      },
      ${k("breachedAt")} = case when x.${k("id")} = any (v_fresh) then now() else x.${k("breachedAt")} end
    where x.${k("subjectType")} = record_sla_event.subject_type and x.${k("subjectId")} = record_sla_event.subject_id
      and x.${k("metAt")} is null and ${metric("x")} = any (v_meet)
    returning *
  loop
    if v_clock.${k("id")} = any (v_fresh) then
      ${record("sla.breached")}
    end if;
    ${record("sla.completed", `, 'late', v_clock.${k("id")} = any (v_late)`)}
  end loop;
  select x.* into v_policy from ${t("clocks")} c join ${t("policies")} x on x.${p("id")} = c.${k("policy")}
  where c.${k("subjectType")} = record_sla_event.subject_type and c.${k("subjectId")} = record_sla_event.subject_id
  order by c.${clockOrder} desc limit 1;
  ${ctx.has("clocks", "priority") ? `select c.${k("priority")} into v_priority from ${t("clocks")} c where c.${k("subjectType")} = record_sla_event.subject_type and c.${k("subjectId")} = record_sla_event.subject_id order by c.${clockOrder} desc limit 1;\n  ` : ""}if v_policy.${p("id")} is not null then
    if record_sla_event.event = 'responded' and ${target("v_policy", "'next_response'", "v_priority")} is not null
      and exists (select 1 from ${t("clocks")} x where x.${k("subjectType")} = record_sla_event.subject_type and x.${k("subjectId")} = record_sla_event.subject_id and x.${k("metric")} = 'resolution' and x.${k("metAt")} is null) then
      insert into ${t("clocks")} (${k("tenant")}, ${k("subjectType")}, ${k("subjectId")}, ${k("policy")}, ${k("metric")}, ${k("startedAt")}, ${k("dueAt")}${ctx.has("clocks", "priority") ? `, ${k("priority")}` : ""})
      values (v_policy.${p("tenant")}, record_sla_event.subject_type, record_sla_event.subject_id, v_policy.${p("id")}, 'next_response', now(),
        ${due("v_policy", "now()", target("v_policy", "'next_response'", "v_priority"))}${ctx.has("clocks", "priority") ? ", v_priority" : ""})
      on conflict do nothing;
    elsif record_sla_event.event = 'reopened' and ${target("v_policy", "'resolution'", "v_priority")} is not null then
      insert into ${t("clocks")} (${k("tenant")}, ${k("subjectType")}, ${k("subjectId")}, ${k("policy")}, ${k("metric")}, ${k("startedAt")}, ${k("dueAt")}${ctx.has("clocks", "priority") ? `, ${k("priority")}` : ""})
      values (v_policy.${p("tenant")}, record_sla_event.subject_type, record_sla_event.subject_id, v_policy.${p("id")}, 'resolution', now(),
        ${due("v_policy", "now()", target("v_policy", "'resolution'", "v_priority"))}${ctx.has("clocks", "priority") ? ", v_priority" : ""})
      on conflict do nothing;
    end if;
  end if;
  return ${fn("sla_clocks_of")}(record_sla_event.subject_type, record_sla_event.subject_id);
end;
$$;
${userGrant(`${fn("record_sla_event")}(text, text, text)`)}

-- A record's clocks the caller can see, newest first, with their state:
-- running, paused, met, breached; whether it failed (breached once, even if
-- met since: the flag stays); the seconds left; and the seconds since the
-- start, in total (elapsedSeconds) and paused (pausedSeconds, the open pause
-- included), until the clock was met.
create or replace function ${fn("sla_clocks_of")}(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
    'state', case
      when x.${k("metAt")} is not null then 'met'
      when x.${k("pausedAt")} is not null then 'paused'
      when x.${k("dueAt")} < now() then 'breached'
      else 'running' end,
    'failed', ${ctx.has("clocks", "failedAt") ? `x.${k("failedAt")} is not null or ` : ""}x.${k("breachedAt")} is not null or (x.${k("metAt")} is null and x.${k("pausedAt")} is null and x.${k("dueAt")} < now()),
    'secondsLeft', case when x.${k("metAt")} is null then extract(epoch from x.${k("dueAt")} - coalesce(x.${k("pausedAt")}, now()))::integer end,
    'elapsedSeconds', extract(epoch from coalesce(x.${k("metAt")}, now()) - x.${k("startedAt")})::integer,
    'pausedSeconds', x.${k("pausedSeconds")} + case when x.${k("metAt")} is null and x.${k("pausedAt")} is not null then extract(epoch from now() - x.${k("pausedAt")})::integer else 0 end
  ) order by x.${clockOrder} desc, x.${k("metric")}), '[]'::jsonb)
  from ${t("clocks")} x
  where x.${k("subjectType")} = sla_clocks_of.subject_type and x.${k("subjectId")} = sla_clocks_of.subject_id
$$;
${userGrant(`${fn("sla_clocks_of")}(text, text)`)}

-- Records warnings and breaches of running clocks and notifies the record's
-- watchers. Run it every minute or so from a job. Returns how many changed.
create or replace function ${fn("check_sla_clocks")}()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_clock ${t("clocks")};
  v_count integer := 0;
  v_claims text;${policyHas("escalations") ? "\n  v_step record;\n  v_result text;" : ""}
begin
  for v_clock in
    update ${t("clocks")} x set ${k("breachedAt")} = now()${ctx.has("clocks", "failedAt") ? `, ${k("failedAt")} = coalesce(x.${k("failedAt")}, now())` : ""}
    where x.${k("metAt")} is null and x.${k("pausedAt")} is null and x.${k("breachedAt")} is null and x.${k("dueAt")} < now()
    returning *
  loop
    ${record("sla.breached")}
    ${notify("breached")}
    v_count := v_count + 1;
  end loop;
  for v_clock in
    update ${t("clocks")} x set ${k("warnedAt")} = now()
    from ${t("policies")} y
    where y.${p("id")} = x.${k("policy")} and x.${k("metAt")} is null and x.${k("pausedAt")} is null and x.${k("warnedAt")} is null
      and x.${k("breachedAt")} is null
      and now() >= x.${k("startedAt")} + (x.${k("dueAt")} - x.${k("startedAt")}) * ${policy("y", "warnAtBps", "8000")} / 10000.0
    returning x.*
  loop
    ${record("sla.warned")}
    ${notify("warned")}
    v_count := v_count + 1;
  end loop;
${ladder}
  return v_count;
end;
$$;
${serviceGrant(`${fn("check_sla_clocks")}()`)}
${list.map((binding) => bindingTrigger(binding, fn)).join("\n")}
`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "sla_due_at",
      args: ["timestamptz", "integer", "boolean", "date[]", "text"],
      returns: "timestamptz",
    },
    {
      name: "upsert_sla_calendar",
      args: ["{id}", "uuid", "jsonb"],
      returns: "jsonb",
    },
    { name: "list_sla_calendars", args: ["{id}"], returns: "jsonb" },
    { name: "delete_sla_calendar", args: ["uuid"], returns: "boolean" },
    {
      name: "upsert_sla_policy",
      args: ["{id}", "uuid", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "start_sla_clocks",
      args: ["text", "text", "text", "boolean"],
      returns: "jsonb",
    },
    {
      name: "record_sla_event",
      args: ["text", "text", "text"],
      returns: "jsonb",
    },
    { name: "sla_clocks_of", args: ["text", "text"], returns: "jsonb" },
    { name: "check_sla_clocks", args: [], returns: "integer" },
  ];
}

const CONTRIBUTES: BlockContributes = {
  subjects: (own) => {
    if (!own.installed("tasks") || own.of("tasks").mode === "custom") {
      return [];
    }

    const work = own.of("tasks");
    const k = (column: string): string => `k.${own.col("clocks", column)}`;

    return [
      {
        work: `select 'sla'::text, ${k("subjectType")}::text, ${k("subjectId")}::text, ${k("id")}::text, null::text,
      ${k("dueAt")}
    from ${own.table("clocks")} k
    where ${k("subjectType")} = ${sqlString(taskType(work))}
      and ${k("warnedAt")} is not null
      and ${k("metAt")} is null
      and ${myWorkTenant(k("tenant"))}
      and exists (
        select 1 from ${work.table("assignees")} a
        where a.${work.col("assignees", "item")}::text = ${k("subjectId")}::text
          and a.${work.col("assignees", "user")} = v_me)`,
      },
    ];
  },
};

export const SLA: BlockSqlDefinition = {
  contributes: CONTRIBUTES,
  name: "sla",
  scopes: ["tenant"],
  title: "Service levels",
  description:
    "Service levels on any registered record: first response, next response and resolution clocks from a policy per type, priority and criteria, business hours with holiday calendars, pauses while the record waits, a failed flag that stays after a breach, and warnings and breaches a job records.",
  requires: ["memberships", "permissions", "subjects"],
  integrates: ["outbox", "notifications", "tasks", "automations"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 2,
  upgrades: [
    {
      from: 1,
      description:
        "sla_policies.warn_at_percent becomes warn_at_bps, sla_escalations.at_percent becomes at_bps and the `at` of every escalation step becomes `atBps`, all in basis points (10000 is the whole time). The step multiplies each stored percentage by 100, so a step that fired does not fire again.",
      sql: bpsUpgrade,
    },
  ],
  internal: [
    "sla_subject_readable",
    "sla_holidays",
    "sla_time_zone",
    "sla_subject_row",
  ],
  names: NAMES,
  contract,
  build,
};
