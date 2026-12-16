import type { TimeRulesEvents } from "../../blocks/time-rules/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { statesCheck, statusEvent } from "../machines.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { extraFieldsArg, lockTable, schemaPreamble } from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";
import { byEmployee } from "./time-entries-owner.ts";
import {
  TIME_RULE_RESERVED,
  timeRuleFunctions,
} from "./time-rules-functions.ts";
import { TIME_RULE_MACHINES } from "./time-rules-machines.ts";

const PROFILE_PAYLOAD = ["organizationId", "id", "name", "rules"] as const;

const RUN_PAYLOAD = [
  "organizationId",
  "id",
  "profileId",
  "userId",
  "fromDate",
  "toDate",
  "minutes",
] as const;

const EVENTS: BlockSqlEvents<TimeRulesEvents> = {
  "time_rule_profile.updated": {
    subject: "time-rule-profiles",
    payload: PROFILE_PAYLOAD,
  },
  "time_rule_profile.deleted": {
    subject: "time-rule-profiles",
    payload: PROFILE_PAYLOAD,
  },
  "time_rule_run.applied": { subject: "time-rule-runs", payload: RUN_PAYLOAD },
  "time_rule_run.reversed": { subject: "time-rule-runs", payload: RUN_PAYLOAD },
  "time_rule_run.status_changed": statusEvent("time-rule-runs"),
};

const NAMES: BlockSqlNames = {
  entities: {
    time_rule_profile: { table: "profiles", singular: "time_rule_profile" },
    time_rule_run: { table: "runs", singular: "time_rule_run" },
  },
  events: EVENTS,
  tables: {
    profiles: {
      name: "time_rule_profiles",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        defaultType: "default_type",
        breakAfterMinutes: "break_after_minutes",
        breakMinutes: "break_minutes",
        timeZone: "time_zone",
        country: "country",
        region: "region",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    rules: {
      name: "time_rules",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        profile: "profile_id",
        position: "position",
        name: "name",
        hourType: "hour_type",
        component: "component",
        multiplierBps: "multiplier_bps",
        conditions: "conditions",
      },
    },
    runs: {
      name: "time_rule_runs",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        profile: "profile_id",
        userId: "user_id",
        fromDate: "from_date",
        toDate: "to_date",
        status: "status",
        minutes: "minutes",
        createdBy: "created_by",
        createdAt: "created_at",
        reversedBy: "reversed_by",
        reversedAt: "reversed_at",
      },
    },
    lines: {
      name: "time_rule_lines",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        run: "run_id",
        userId: "user_id",
        entry: "entry_id",
        on: "on_date",
        startsAt: "starts_at",
        endsAt: "ends_at",
        minutes: "minutes",
        rule: "rule_id",
        ruleName: "rule_name",
        hourType: "hour_type",
        component: "component",
        multiplierBps: "multiplier_bps",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const profiles = ctx.table("profiles");
  const rules = ctx.table("rules");
  const runs = ctx.table("runs");
  const lines = ctx.table("lines");
  const p = (column: string): string => ctx.col("profiles", column);
  const r = (column: string): string => ctx.col("rules", column);
  const n = (column: string): string => ctx.col("runs", column);
  const l = (column: string): string => ctx.col("lines", column);
  const read = ctx.permission("read", moduleOperations("time-rules").read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  return `
-- A profile of rules that turn logged hours into hour types: the zone the
-- clock is read in, the type minutes get when no rule claims them, an unpaid
-- break taken off long entries, and the country and region whose public
-- holidays the rules read.
create table if not exists ${profiles} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("tenant")} ${ctx.idType} not null,
  ${p("name")} text not null check (length(${p("name")}) between 1 and 200),
  ${p("defaultType")} text not null default 'regular' check (length(${p("defaultType")}) between 1 and 60),
  ${p("breakAfterMinutes")} integer check (${p("breakAfterMinutes")} is null or ${p("breakAfterMinutes")} > 0),
  ${p("breakMinutes")} integer check (${p("breakMinutes")} is null or ${p("breakMinutes")} > 0),
  ${p("timeZone")} text not null default 'UTC' check (length(${p("timeZone")}) between 1 and 100),
  ${p("country")} char(2) check (${p("country")} is null or ${p("country")} ~ '^[A-Z]{2}$'),
  ${p("region")} text check (${p("region")} is null or ${p("region")} ~ '^[A-Z0-9]{1,6}$'),
  ${p("createdBy")} uuid,
  ${p("createdAt")} timestamptz not null default now(),
  ${p("updatedAt")} timestamptz not null default now(),
  check ((${p("breakAfterMinutes")} is null) = (${p("breakMinutes")} is null))
);
create unique index if not exists ${index("profiles", "name_key")} on ${profiles} (${p("tenant")}, lower(${p("name")}));
${lockTable(profiles, { read: true })}
${readPolicy("profiles", profiles, p("tenant"))}

-- The rules of a profile in order. The first rule a minute matches claims it:
-- its hour type, its wage component (such as an evening allowance) and its
-- multiplier in basis points (12500 pays 125%). conditions is a JSON object
-- of: weekdays (ISO numbers, 1 Monday to 7 Sunday), from and to (HH:MM in
-- the profile's zone; from after to wraps midnight), publicHoliday (true or
-- false) and weeklyAfterHours (minutes past this many hours in the ISO week).
create table if not exists ${rules} (
  ${r("id")} uuid primary key default gen_random_uuid(),
  ${r("tenant")} ${ctx.idType} not null,
  ${r("profile")} uuid not null references ${profiles} (${p("id")}) on delete cascade,
  ${r("position")} integer not null check (${r("position")} >= 0),
  ${r("name")} text not null check (length(${r("name")}) between 1 and 200),
  ${r("hourType")} text not null check (length(${r("hourType")}) between 1 and 60),
  ${r("component")} text check (${r("component")} is null or length(${r("component")}) between 1 and 60),
  ${r("multiplierBps")} integer not null default 10000 check (${r("multiplierBps")} between 0 and 100000),
  ${r("conditions")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${r("conditions")}) = 'object'),
  unique (${r("profile")}, ${r("position")})
);
${lockTable(rules, { read: true })}
${readPolicy("rules", rules, r("tenant"))}

-- A run unravels the logged hours of a period, for one person or everyone,
-- by a profile. Raw time entries are never changed: a run only adds lines, and
-- reversing it takes them out of use, so what is paid goes back to the entries.
create table if not exists ${runs} (
  ${n("id")} uuid primary key default gen_random_uuid(),
  ${n("tenant")} ${ctx.idType} not null,
  ${n("profile")} uuid not null references ${profiles} (${p("id")}) on delete restrict,
  ${n("userId")} uuid,
  ${n("fromDate")} date not null,
  ${n("toDate")} date not null,
  ${n("status")} text not null default 'applied' check (${statesCheck(ctx, TIME_RULE_MACHINES, "runs")}),
  ${n("minutes")} integer not null default 0 check (${n("minutes")} >= 0),
  ${n("createdBy")} uuid,
  ${n("createdAt")} timestamptz not null default now(),
  ${n("reversedBy")} uuid,
  ${n("reversedAt")} timestamptz,
  check (${n("toDate")} >= ${n("fromDate")}),
  check ((${n("status")} = 'reversed') = (${n("reversedAt")} is not null)),
  unique (${n("tenant")}, ${n("id")})
);
create index if not exists ${index("runs", "tenant_idx")} on ${runs} (${n("tenant")}, ${n("fromDate")} desc);
create index if not exists ${index("runs", "profile_idx")} on ${runs} (${n("profile")});
${lockTable(runs, { read: true })}
${readPolicy("runs", runs, n("tenant"))}

-- One stretch of a time entry that one rule claimed, with the minutes it
-- covers. The rule's name is kept, so a line still says what moved it after
-- the rule is edited or deleted.
create table if not exists ${lines} (
  ${l("id")} uuid primary key default gen_random_uuid(),
  ${l("tenant")} ${ctx.idType} not null,
  ${l("run")} uuid not null,
  ${l("userId")} uuid not null,
  ${l("entry")} uuid not null,
  ${l("on")} date not null,
  ${l("startsAt")} timestamptz not null,
  ${l("endsAt")} timestamptz not null,
  ${l("minutes")} integer not null check (${l("minutes")} > 0),
  ${l("rule")} uuid,
  ${l("ruleName")} text not null,
  ${l("hourType")} text not null,
  ${l("component")} text,
  ${l("multiplierBps")} integer not null default 10000,
  foreign key (${l("tenant")}, ${l("run")}) references ${runs} (${n("tenant")}, ${n("id")}) on delete cascade
);
create index if not exists ${index("lines", "run_idx")} on ${lines} (${l("tenant")}, ${l("run")});
create index if not exists ${index("lines", "user_idx")} on ${lines} (${l("tenant")}, ${l("userId")}, ${l("on")});
${lockTable(lines, { read: true })}
${readPolicy("lines", lines, l("tenant"))}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const time = ctx.of("time-entries");

  if (time.mode === "custom") {
    throw new TypeError(
      "blocks.time-rules needs the time-entries tables; time-entries can't be in custom mode",
    );
  }

  if (byEmployee(time)) {
    throw new TypeError(
      "blocks.time-rules reads time entries owned by users; set blocks.time-entries.options.owner to user",
    );
  }

  return `${schemaPreamble(ctx)}
-- Time rules: profiles of ordered rules that turn logged hours into hour types
-- and wage components, a dry run that shows which rule claimed each stretch
-- and how it differs from the last run, and reversal by run.
${tables(ctx)}${timeRuleFunctions(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("profiles", TIME_RULE_RESERVED),
  ).contract;

  return [
    {
      name: "save_time_rule_profile",
      args: ["{id}", "jsonb", "jsonb", ...extra],
      returns: "jsonb",
    },
    { name: "get_time_rule_profile", args: ["uuid"], returns: "jsonb" },
    { name: "list_time_rule_profiles", args: ["{id}"], returns: "jsonb" },
    { name: "delete_time_rule_profile", args: ["uuid"], returns: "jsonb" },
    {
      name: "unravel_time",
      args: ["{id}", "uuid", "date", "date", "uuid", "boolean"],
      returns: "jsonb",
    },
    { name: "reverse_time_rule_run", args: ["uuid"], returns: "jsonb" },
    { name: "get_time_rule_run", args: ["uuid"], returns: "jsonb" },
    { name: "list_time_rule_runs", args: ["{id}"], returns: "jsonb" },
    {
      name: "time_rule_totals",
      args: ["{id}", "date", "date", "uuid"],
      returns: "jsonb",
    },
  ];
}

export const TIME_RULES: BlockSqlDefinition = {
  name: "time-rules",
  scopes: ["tenant"],
  title: "Time rules",
  description:
    "Profiles of ordered rules that turn logged hours into hour types and wage components by weekday, time band, public holiday and weekly total, with a break rule, a dry run that shows which rule claimed each stretch and how it differs from the last run, reversal by run, and totals that feed payroll export.",
  requires: ["memberships", "permissions", "time-entries"],
  integrates: ["outbox", "audit", "public-holidays"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  machines: TIME_RULE_MACHINES,
  build,
  internal: ["time_rules_evaluate"],
};
