import type { UsageEvents } from "../../blocks/usage/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockMachine } from "../machines.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";

import { fillTemplate } from "../../core/access-sql.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { statesCheck, statusEvent } from "../machines.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  loadRecordUnguarded,
  requireTouched,
  whenUntouched,
} from "../record-guard.ts";
import {
  defaultPartition,
  defaultPartitionName,
  fail,
  lockTable,
  MONTHLY_PARTITIONS,
  notDistinct,
  raise,
  registerPartitions,
  revokeTable,
  schemaPreamble,
  SERVICE_CALLER,
} from "../shared.ts";
import { accessModel, moduleOperations } from "./permissions-model.ts";
import { usageBillingContract, usageBillingSql } from "./usage-billing.ts";
import { usageHistorySql } from "./usage-history.ts";
import {
  usageKindsContract,
  usageKindsSql,
  USAGE_CONTRIBUTES,
  usageRefreshSchedule,
} from "./usage-kinds.ts";
import {
  METER,
  isMeterTable,
  qualifiedTable,
  metersOf,
  publicCatalog,
} from "./usage-meters.ts";

const EVENTS: BlockSqlEvents<UsageEvents> = {
  "usage_lease.status_changed": statusEvent("usage-leases"),
};

const NAMES: BlockSqlNames = {
  options: ["meters", "history", "partitioned"],
  events: EVENTS,
  hooks: ["usage_billing_period"],
  tables: {
    counters: {
      name: "usage_counters",
      app: { writes: false },
      lifecycle: { tenant: "tenant" },
      columns: {
        tenant: "tenant_id",
        meter: "meter",
        day: "day",
        value: "value",
        reported: "reported_value",
        updatedAt: "updated_at",
      },
      optional: ["reported", "updatedAt"],
    },
    events: {
      name: "usage_events",
      app: { writes: false },
      lifecycle: { tenant: "tenant" },
      columns: {
        tenant: "tenant_id",
        meter: "meter",
        key: "idempotency_key",
        quantity: "quantity",
        recordedAt: "recorded_at",
      },
    },
    history: {
      name: "usage_history",
      app: { writes: false },
      lifecycle: { user: "actor", tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        meter: "meter",
        quantity: "quantity",
        actor: "actor_id",
        source: "source",
        metadata: "metadata",
        recordedAt: "recorded_at",
      },
      optional: ["source", "metadata"],
    },
    distinct: {
      name: "usage_distinct",
      app: { writes: false },
      lifecycle: { tenant: "tenant" },
      columns: {
        tenant: "tenant_id",
        meter: "meter",
        periodStart: "period_start",
        subject: "subject",
        firstSeen: "first_seen",
      },
      optional: ["firstSeen"],
    },
    prices: {
      name: "usage_meter_prices",
      app: { writes: false },
      columns: {
        meter: "meter",
        currency: "currency",
        unitAmount: "unit_amount",
        included: "included",
        label: "label",
      },
      optional: ["label"],
    },
    billed: {
      name: "usage_billed_periods",
      app: { writes: false },
      lifecycle: { tenant: "tenant" },
      columns: {
        tenant: "tenant_id",
        periodStart: "period_start",
        periodEnd: "period_end",
        invoice: "invoice_id",
        billedAt: "billed_at",
      },
    },
    quotas: {
      name: "usage_quotas",
      app: { writes: false },
      lifecycle: { tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        plan: "plan",
        meter: "meter",
        limit: "limit",
        period: "period",
        createdAt: "created_at",
      },
      optional: ["createdAt"],
      typed: ["period"],
    },
    leases: {
      name: "usage_leases",
      app: { writes: false },
      lifecycle: { user: "actor", tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        meter: "meter",
        key: "idempotency_key",
        cap: "cap_quantity",
        status: "status",
        settledQuantity: "settled_quantity",
        startedAt: "started_at",
        expiresAt: "expires_at",
        settledAt: "settled_at",
        source: "source",
        metadata: "metadata",
        actor: "actor_id",
      },
    },
  },
};

const REPORT_MAX_AGE_DAYS = 34;

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const id = ctx.idType;
  const counters = ctx.table("counters");
  const events = ctx.table("events");
  const quotas = ctx.table("quotas");
  const cc = (logical: string): string => ctx.col("counters", logical);
  const ec = (logical: string): string => ctx.col("events", logical);
  const qc = (logical: string): string => ctx.col("quotas", logical);
  const leases = ctx.table("leases");
  const lc = (logical: string): string => ctx.col("leases", logical);
  const history = ctx.table("history");
  const hc = (logical: string): string => ctx.col("history", logical);
  const keepHistory = ctx.flag("history", false);

  // The app's history table stays as the app made it: the module neither
  // converts nor partitions it.
  const partitioned =
    keepHistory && ctx.owns("history") && ctx.flag("partitioned", false);

  const hasCounter = (logical: string): boolean => ctx.has("counters", logical);

  const hasHistory = (logical: string): boolean => ctx.has("history", logical);

  const counterTouch = hasCounter("updatedAt")
    ? `, ${cc("updatedAt")} = now()`
    : "";

  const quotaPeriod = (alias: string): string =>
    ctx.owns("quotas")
      ? `${alias}.${qc("period")}`
      : `${alias}.${qc("period")}::text`;

  const historyColumns = [
    "tenant",
    "meter",
    "quantity",
    "actor",
    "source",
    "metadata",
  ].filter(hasHistory);

  const historyValues = (
    caller: "record_usage" | "consume_quota",
  ): Readonly<Record<string, string>> => ({
    actor: `case when ${SERVICE_CALLER} then coalesce(${caller}.actor, auth.uid()) else auth.uid() end`,
    source: `${caller}.source`,
    metadata: `coalesce(${caller}.metadata, '{}')`,
  });

  const historySequence = `${ctx.schema}.${ctx.naming.rename("usage_history_id_seq")}`;
  const fn = (name: string): string => ctx.fn(name);
  const permissions = moduleOperations("usage");

  const canRead = (tenant: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, ctx.permission("read", permissions.read))})`;

  const readPolicy = (tenant: string): string =>
    ctx.scope.check(tenant, ctx.permission("read", permissions.read));

  const memberIds =
    accessModel(ctx) === "provider"
      ? layout.accessProvider?.functions.memberIds
      : undefined;

  const providerScope = layout.accessProvider?.scope ?? "tenant";

  const member = (tenant: string): string =>
    memberIds === undefined
      ? `(${SERVICE_CALLER} or coalesce(${ctx.of("memberships").fn("has_organization_role")}(${tenant}), false))`
      : `(${SERVICE_CALLER} or ${tenant}::text in (select t.id::text from ${fillTemplate("authorization.functions.memberIds", memberIds, { scope: providerScope })} as t(id)))`;

  const canRecord = (tenant: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, ctx.permission("record", permissions.record))})`;

  // used is the quota period's usage, as usage_status reports it; today the UTC day's.
  // When the period is 'day', today and used are the same value, avoiding a second scan.
  const outcome = (recorded: "true" | "false"): string =>
    `(select jsonb_build_object('recorded', ${recorded}, 'used', s.used, 'today', case when s.period = 'day' then s.used else ${fn("usage_used")}(tenant, meter, 'day') end) from (select p.period, ${fn("usage_used")}(tenant, meter, p.period) as used from (select coalesce((select q.period from ${fn("usage_quota")}(tenant, meter) q), 'month') as period) p) s)`;

  // Plan quotas apply to tenants with that entitlement key, to tenants on that
  // plan key when entitlements read a plan catalog, or to every tenant with
  // plan '*'.
  const meters = metersOf(ctx);

  const table =
    meters !== undefined && isMeterTable(meters) ? meters : undefined;

  const catalog =
    table === undefined
      ? `${sqlString(
          JSON.stringify(
            publicCatalog(
              meters !== undefined && !isMeterTable(meters)
                ? meters
                : undefined,
            ),
          ),
        )}::jsonb`
      : `(select coalesce(jsonb_object_agg(m.${sqlIdent(table.key)}::text, jsonb_strip_nulls(jsonb_build_object(${(
          ["unit", "category", "label"] as const
        )
          .flatMap((name) => {
            const column = table[name];

            return column === undefined
              ? []
              : [`'${name}', m.${sqlIdent(column)}::text`];
          })
          .join(", ")}))), '{}'::jsonb)
    from ${qualifiedTable(table.table)} m${table.active ? ` where m.${sqlIdent(table.active)}` : ""})`;

  const meterCheck = meters
    ? `
  if not (${fn("usage_meters")}() ? meter) then
    ${raise("Unknown meter %", "22023", "USAGE_METER_UNKNOWN", "meter")}
  end if;`
    : "";

  const billingHook = sqlString(
    `${ctx.hookTarget("usage_billing_period")}(${id})`,
  );

  const periodCheck = `${qc("period")} in ('day', 'week', 'month', 'year', 'billing')`;
  const quotaNames = ctx.tableName("quotas");

  const periodConstraint = sqlIdent(
    `${quotaNames.name}_${qc("period").replaceAll('"', "")}_check`,
  );

  const planKeys =
    typeof layout.entitlements?.source === "object"
      ? ` or q.${qc("plan")} = any (better_supabase.tenant_plans(tenant))`
      : "";

  const entitled = ctx.entitlements("tenant");

  const entitlementsCustomer =
    ctx.installed("entitlements") &&
    (layout.entitlements?.source ?? "stripe-sync") === "stripe-sync";

  const billing =
    ctx.installed("billing") && ctx.of("billing").manages
      ? ctx.of("billing")
      : undefined;

  const stripeCustomer = entitlementsCustomer
    ? "better_supabase.tenant_stripe_customer(p.tenant)"
    : billing === undefined
      ? undefined
      : `(select bc.${billing.col("customers", "customer")} from ${billing.table("customers")} bc where bc.${billing.col("customers", "tenant")} = p.tenant)`;

  const planMatches = entitled
    ? `q.${qc("plan")} = '*' or q.${qc("plan")} = any (${entitled})${planKeys}`
    : `q.${qc("plan")} = '*'`;

  const planMatchesOnce = entitled
    ? `q.${qc("plan")} = '*' or q.${qc("plan")} = any ((select ${ctx.entitlements("usage_overview.tenant") ?? entitled})::text[])${planKeys === "" ? "" : ` or q.${qc("plan")} = any ((select better_supabase.tenant_plans(usage_overview.tenant))::text[])`}`
    : `q.${qc("plan")} = '*'`;

  const planQuotas = `exists (select 1 from ${quotas} pq where pq.${qc("meter")} = any (usage_quotas_for.meters) and pq.${qc("tenant")} is null and pq.${qc("plan")} <> '*')`;

  return `${schemaPreamble(ctx)}
-- Usage per tenant, meter and UTC day. Quotas sum the days of their period.
create table if not exists ${counters} (
  ${cc("tenant")} ${id} not null,
  ${cc("meter")} text not null check (${cc("meter")} ~ ${METER}),
  ${cc("day")} date not null,
  ${cc("value")} numeric not null default 0 check (${cc("value")} >= 0),${
    hasCounter("reported")
      ? `\n  ${cc("reported")} numeric not null default 0 check (${cc("reported")} >= 0),`
      : ""
  }${
    hasCounter("updatedAt")
      ? `\n  ${cc("updatedAt")} timestamptz not null default now(),`
      : ""
  }
  primary key (${cc("tenant")}, ${cc("meter")}, ${cc("day")})
);${
    ctx.owns("counters")
      ? `
-- Quantities are numeric, so a meter can count fractions (GB-hours, credits).
alter table ${counters} alter column ${cc("value")} type numeric;${
          hasCounter("reported")
            ? `\nalter table ${counters} alter column ${cc("reported")} type numeric;`
            : ""
        }`
      : `
create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("counters").name}_day_key`)} on ${counters} (${cc("tenant")}, ${cc("meter")}, ${cc("day")});`
  }${
    hasCounter("reported")
      ? `
create index if not exists usage_counters_unreported_idx on ${counters} (${cc("day")})
  where ${cc("value")} > ${cc("reported")};`
      : ""
  }
alter table ${counters} enable row level security;
${revokeTable(counters)}
grant select on ${counters} to authenticated;
grant all on ${counters} to service_role;
${renderPolicy(makePolicy({ table: counters, name: "usage_counters_read", command: "select", roles: ["authenticated"], using: readPolicy(cc("tenant")) }), { target: counters })}

-- One row per idempotency key, so a retried increment counts once.
create table if not exists ${events} (
  ${ec("tenant")} ${id} not null,
  ${ec("meter")} text not null,
  ${ec("key")} text not null,
  ${ec("quantity")} numeric not null,
  ${ec("recordedAt")} timestamptz not null default now(),
  primary key (${ec("tenant")}, ${ec("meter")}, ${ec("key")})
);
${
  ctx.owns("events")
    ? `alter table ${events} alter column ${ec("quantity")} type numeric;`
    : `create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("events").name}_key_key`)} on ${events} (${ec("tenant")}, ${ec("meter")}, ${ec("key")});`
}
${
  keepHistory
    ? `
-- options.history: one row per recorded quantity, with who (actor_id) and
-- what (source, metadata) used it, for a usage page.
${
  partitioned
    ? `create sequence if not exists ${historySequence};
`
    : ""
}create table if not exists ${history} (
  ${partitioned ? `${hc("id")} bigint not null default nextval('${historySequence}')` : `${hc("id")} bigint generated always as identity primary key`},
  ${hc("tenant")} ${id} not null,
  ${hc("meter")} text not null,
  ${hc("quantity")} numeric not null,
  ${hc("actor")} uuid,${
    hasHistory("source")
      ? `\n  ${hc("source")} text check (length(${hc("source")}) <= 200),`
      : ""
  }${
    hasHistory("metadata")
      ? `\n  ${hc("metadata")} jsonb not null default '{}',`
      : ""
  }
  ${hc("recordedAt")} timestamptz not null default now()${
    partitioned
      ? `,
  primary key (${hc("id")}, ${hc("recordedAt")})
) partition by range (${hc("recordedAt")});
${defaultPartition(history, defaultPartitionName(ctx.tableName("history")))}
revoke all on sequence ${historySequence} from public, anon, authenticated;
grant usage on sequence ${historySequence} to service_role;`
      : `
);`
  }
create index if not exists usage_history_tenant_idx on ${history} (${hc("tenant")}, ${hc("recordedAt")} desc, ${hc("id")} desc);
alter table ${history} enable row level security;
${revokeTable(history)}
grant select on ${history} to authenticated;
grant all on ${history} to service_role;
${renderPolicy(makePolicy({ table: history, name: "usage_history_read", command: "select", roles: ["authenticated"], using: readPolicy(hc("tenant")) }), { target: history })}${
        partitioned
          ? `

${MONTHLY_PARTITIONS}
${registerPartitions(history)}`
          : ""
      }
`
    : ""
}
create index if not exists usage_events_recorded_at_idx on ${events} (${ec("recordedAt")});
${lockTable(events)}

-- A tenant row overrides the plan rows; of several plan rows the highest
-- limit wins. A null limit is unlimited, so it wins over every limit.
create table if not exists ${quotas} (
  ${qc("id")} uuid primary key default gen_random_uuid(),
  ${qc("tenant")} ${id},
  ${qc("plan")} text,
  ${qc("meter")} text not null check (${qc("meter")} ~ ${METER}),
  ${qc("limit")} numeric check (${qc("limit")} >= 0),
  ${qc("period")} text not null default 'month' check (${periodCheck}),${
    ctx.has("quotas", "createdAt")
      ? `\n  ${qc("createdAt")} timestamptz not null default now(),`
      : ""
  }
  check ((${qc("tenant")} is null) <> (${qc("plan")} is null)),
  unique nulls not distinct (${qc("tenant")}, ${qc("plan")}, ${qc("meter")})
);${
    ctx.owns("quotas")
      ? `
alter table ${quotas} alter column ${qc("limit")} type numeric;
alter table ${quotas} alter column ${qc("limit")} drop not null;
alter table ${quotas} drop constraint if exists ${periodConstraint};
alter table ${quotas} add constraint ${periodConstraint} check (${periodCheck});`
      : ""
  }
alter table ${quotas} enable row level security;
${revokeTable(quotas)}
grant select on ${quotas} to authenticated;
grant all on ${quotas} to service_role;
${renderPolicy(makePolicy({ table: quotas, name: "usage_quotas_read", command: "select", roles: ["authenticated"], using: `${qc("tenant")} is null or ${readPolicy(qc("tenant"))}` }), { target: quotas })}

-- The quota that applies to each pair of tenants and meters that has one. It
-- resolves each distinct tenant's plans once, then picks a quota per pair in
-- the order usage_quota uses: the tenant's own row, then the highest plan
-- limit, where a null (unlimited) limit is highest. A tenant's entitlements
-- and plans are read only when a plan quota on these meters exists, as
-- usage_quota did before.
create or replace function ${fn("usage_quotas_for")}(tenants ${id}[], meters text[])
returns table (tenant ${id}, meter text, quota_limit numeric, period text)
language sql
stable
security definer
set search_path = ''
as $$
  with t as materialized (
    select d.tenant${entitled ? `, case when ${planQuotas} then ${ctx.entitlements("d.tenant")}::text[] end as entitled` : ""}${planKeys === "" ? "" : `, case when ${planQuotas} then better_supabase.tenant_plans(d.tenant)::text[] end as plans`}
    from (select distinct u.tenant from unnest(usage_quotas_for.tenants) u(tenant) where u.tenant is not null) d
  )
  select distinct on (t.tenant, q.${qc("meter")}) t.tenant, q.${qc("meter")}, q.${qc("limit")}, ${quotaPeriod("q")}
  from t
  join ${quotas} q on q.${qc("meter")} = any (usage_quotas_for.meters)
    and (q.${qc("tenant")} = t.tenant or (q.${qc("tenant")} is null and (q.${qc("plan")} = '*'${entitled ? ` or q.${qc("plan")} = any (t.entitled)` : ""}${planKeys === "" ? "" : ` or q.${qc("plan")} = any (t.plans)`})))
  order by t.tenant, q.${qc("meter")}, (q.${qc("tenant")} is not null) desc, q.${qc("limit")} desc nulls first
$$;

-- The quota that applies to tenant and meter, or no row. An unlimited quota
-- is a row with a null quota_limit.
create or replace function ${fn("usage_quota")}(tenant ${id}, meter text)
returns table (quota_limit numeric, period text)
language sql
stable
security invoker
set search_path = ''
as $$
  select q.quota_limit, q.period
  from ${fn("usage_quotas_for")}(array[usage_quota.tenant], array[usage_quota.meter]) q
$$;

-- Sets the quota of one tenant or one plan (exactly one of them) on a meter;
-- a null quota_limit is unlimited. A tenant quota overrides the plan's.
create or replace function ${fn("set_usage_quota")}(
  tenant ${id},
  plan text,
  meter text,
  quota_limit numeric,
  period text default 'month'
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  changed integer;
begin
  if (tenant is null) = (plan is null) then
    ${raise("set_usage_quota needs a tenant or a plan, not both", "22023", "USAGE_QUOTA_TARGET")}
  end if;
${
  ctx.owns("quotas")
    ? `  ${whenUntouched(
        `update ${quotas} q
  set ${qc("limit")} = quota_limit, ${qc("period")} = coalesce(period, 'month')
  where q.${qc("meter")} = meter
    and ${notDistinct(`q.${qc("tenant")}`, "tenant")}
    and ${notDistinct(`q.${qc("plan")}`, "plan")};`,
        `insert into ${quotas} (${qc("tenant")}, ${qc("plan")}, ${qc("meter")}, ${qc("limit")}, ${qc("period")})
    values (tenant, plan, meter, quota_limit, coalesce(period, 'month'));`,
      )}`
    : `  -- The app's period column can be an enum, which a text value can't be assigned to.
  execute format(
    'update ${quotas} q set ${qc("limit")} = $1, ${qc("period")} = %L where q.${qc("meter")} = $2 and ${notDistinct(`q.${qc("tenant")}`, "$3")} and ${notDistinct(`q.${qc("plan")}`, "$4")}',
    coalesce(period, 'month')
  ) using quota_limit, meter, tenant, plan;
  get diagnostics changed = row_count;
  if changed = 0 then
    execute format(
      'insert into ${quotas} (${qc("tenant")}, ${qc("plan")}, ${qc("meter")}, ${qc("limit")}, ${qc("period")}) values ($1, $2, $3, $4, %L)',
      coalesce(period, 'month')
    ) using tenant, plan, meter, quota_limit;
  end if;`
}
end
$$;

-- Removes the quota of one tenant or plan on a meter; true when there was one.
create or replace function ${fn("delete_usage_quota")}(tenant ${id}, plan text, meter text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if (tenant is null) = (plan is null) then
    ${raise("delete_usage_quota needs a tenant or a plan, not both", "22023", "USAGE_QUOTA_TARGET")}
  end if;
  delete from ${quotas} q
  where q.${qc("meter")} = meter
    and ${notDistinct(`q.${qc("tenant")}`, "tenant")}
    and ${notDistinct(`q.${qc("plan")}`, "plan")};
  return found;
end
$$;

-- The window of a period for tenant: the current UTC day, week, month or
-- year, or with 'billing' the app's usage_billing_period(tenant) (the
-- subscription's current period, say), falling back to the month.
create or replace function ${fn("usage_window")}(tenant ${id}, period text default 'month')
returns table (starts_at timestamptz, ends_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_period text := coalesce(usage_window.period, 'month');
  v_start timestamptz;
  v_end timestamptz;
begin
  if v_period = 'billing' then
    if to_regprocedure(${billingHook}) is not null then
      -- Not a literal name, so plpgsql_check passes without the hook.
      execute format('select h.starts_at, h.ends_at from %s($1) h', to_regprocedure(${billingHook})::oid::regproc)
        into v_start, v_end using usage_window.tenant;
    end if;
    if v_start is null or v_end is null or v_end <= v_start then
      v_period := 'month';
      v_start := null;
    end if;
  end if;
  if v_start is null then
    v_start := date_trunc(v_period, now() at time zone 'utc') at time zone 'utc';
    v_end := v_start + ('1 ' || v_period)::interval;
  end if;
  return query select v_start, v_end;
end;
$$;

-- The first UTC day of the window of period that holds day, which can be
-- in an earlier window than now. Earlier billing periods are assumed to be as
-- long as the current one; past 120 of them it falls back to the month.
create or replace function ${fn("usage_window_start")}(tenant ${id}, period text, day date)
returns date
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_start timestamptz;
  v_end timestamptz;
  v_length interval;
  v_steps integer := 0;
begin
  if usage_window_start.period is null then
    return usage_window_start.day;
  end if;
  if usage_window_start.period <> 'billing' then
    return date_trunc(usage_window_start.period, usage_window_start.day)::date;
  end if;
  select w.starts_at, w.ends_at into v_start, v_end
  from ${fn("usage_window")}(usage_window_start.tenant, 'billing') w;
  v_length := age(v_end, v_start);
  while usage_window_start.day < (v_start at time zone 'utc')::date and v_steps < 120 loop
    v_start := v_start - v_length;
    v_steps := v_steps + 1;
  end loop;
  if usage_window_start.day < (v_start at time zone 'utc')::date then
    return date_trunc('month', usage_window_start.day)::date;
  end if;
  return (v_start at time zone 'utc')::date;
end;
$$;

-- Usage of meter in the current window of period, counted by UTC day.
create or replace function ${fn("usage_used")}(tenant ${id}, meter text, period text default 'month')
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(c.${cc("value")}), 0)::numeric
  from ${counters} c, ${fn("usage_window")}(usage_used.tenant, usage_used.period) w
  where c.${cc("tenant")} = usage_used.tenant
    and c.${cc("meter")} = usage_used.meter
    and c.${cc("day")} >= (w.starts_at at time zone 'utc')::date
    and c.${cc("day")} < greatest((w.ends_at at time zone 'utc')::date, (w.starts_at at time zone 'utc')::date + 1)
$$;

-- The meter catalog (options.meters): meter to { unit, category, label }.
create or replace function ${fn("usage_meters")}()
returns jsonb
language sql
${table === undefined ? "immutable" : "stable\nsecurity definer"}
set search_path = ''
as $$
  select ${catalog}
$$;

-- { meter, used, limit, remaining, unlimited, period, resets_at, starts_at }.
-- limit and remaining are null without a quota and for an unlimited one. The
-- quota, the window and the used sum are one query. Needs usage.read, like
-- usage_overview.
create or replace function ${fn("usage_status")}(tenant ${id}, meter text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${canRead("tenant")} then
    ${fail("USAGE_FORBIDDEN", "Not allowed to read usage in this tenant")}
  end if;
  return (
    with quota as (
      select q.${qc("limit")} as quota_limit, ${quotaPeriod("q")} as period
      from ${quotas} q
      where q.${qc("meter")} = usage_status.meter
        and (q.${qc("tenant")} = usage_status.tenant or (q.${qc("tenant")} is null and (${planMatches})))
      order by (q.${qc("tenant")} is not null) desc, q.${qc("limit")} desc nulls first
      limit 1
    ),
    win as (
      select w.starts_at, w.ends_at
      from ${fn("usage_window")}(usage_status.tenant, coalesce((select quota.period from quota), 'month')) w
    ),
    used as (
      select coalesce(sum(c.${cc("value")}), 0)::numeric as used
      from ${counters} c
      cross join win w
      where c.${cc("tenant")} = usage_status.tenant
        and c.${cc("meter")} = usage_status.meter
        and c.${cc("day")} >= (w.starts_at at time zone 'utc')::date
        and c.${cc("day")} < greatest((w.ends_at at time zone 'utc')::date, (w.starts_at at time zone 'utc')::date + 1)
    )
    select jsonb_build_object(
      'meter', usage_status.meter,
      'used', (select used.used from used),
      'limit', (select quota.quota_limit from quota),
      'remaining', case
        when (select quota.quota_limit from quota) is null then null
        else greatest((select quota.quota_limit from quota) - (select used.used from used), 0)
      end,
      'unlimited', (select quota.period from quota) is not null and (select quota.quota_limit from quota) is null,
      'period', coalesce((select quota.period from quota), 'month'),
      'resets_at', (select win.ends_at from win),
      'starts_at', (select win.starts_at from win)
    ) || coalesce(${fn("usage_meters")}() -> usage_status.meter, '{}'::jsonb)
  );
end;
$$;

-- { used, limit, remaining, resets_at } for one meter, without the catalog.
create or replace function ${fn("usage_remaining")}(tenant ${id}, meter text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${canRead("tenant")} then
    ${fail("USAGE_FORBIDDEN", "Not allowed to read usage in this tenant")}
  end if;
  return (
    with quota as (
      select q.${qc("limit")} as quota_limit, ${quotaPeriod("q")} as period
      from ${quotas} q
      where q.${qc("meter")} = usage_remaining.meter
        and (q.${qc("tenant")} = usage_remaining.tenant or (q.${qc("tenant")} is null and (${planMatches})))
      order by (q.${qc("tenant")} is not null) desc, q.${qc("limit")} desc nulls first
      limit 1
    ),
    win as (
      select w.starts_at, w.ends_at
      from ${fn("usage_window")}(usage_remaining.tenant, coalesce((select quota.period from quota), 'month')) w
    ),
    used as (
      select coalesce(sum(c.${cc("value")}), 0)::numeric as used
      from ${counters} c
      cross join win w
      where c.${cc("tenant")} = usage_remaining.tenant
        and c.${cc("meter")} = usage_remaining.meter
        and c.${cc("day")} >= (w.starts_at at time zone 'utc')::date
        and c.${cc("day")} < greatest((w.ends_at at time zone 'utc')::date, (w.starts_at at time zone 'utc')::date + 1)
    )
    select jsonb_build_object(
      'used', (select used.used from used),
      'limit', (select quota.quota_limit from quota),
      'remaining', case
        when (select quota.quota_limit from quota) is null then null
        else greatest((select quota.quota_limit from quota) - (select used.used from used), 0)
      end,
      'resets_at', (select win.ends_at from win)
    )
  );
end;
$$;

-- One row per meter: the tenant's plans and entitlements read once, the quota
-- resolved once, the window once per distinct period, and the counters summed
-- in one grouped join. The catalog is read once.
create or replace function ${fn("usage_overview")}(tenant ${id})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${canRead("tenant")} then
    ${fail("USAGE_FORBIDDEN", "Not allowed to read usage in this tenant")}
  end if;
  return (
    with scoped as materialized (
      select q.* from ${quotas} q
      where q.${qc("tenant")} = usage_overview.tenant
        or (q.${qc("tenant")} is null and (${planMatchesOnce}))
    ),
    meters as (
      select jsonb_object_keys(${fn("usage_meters")}()) as meter
      union
      select q.${qc("meter")} from scoped q
      union
      select distinct c.${cc("meter")} from ${counters} c
      where c.${cc("tenant")} = usage_overview.tenant
    ),
    quota as (
      select distinct on (q.${qc("meter")})
        q.${qc("meter")} as meter,
        q.${qc("limit")} as quota_limit,
        ${quotaPeriod("q")} as period
      from scoped q
      join meters m on m.meter = q.${qc("meter")}
      order by q.${qc("meter")}, (q.${qc("tenant")} is not null) desc, q.${qc("limit")} desc nulls first
    ),
    chosen as (
      select m.meter,
        quota.quota_limit,
        quota.period as quota_period,
        coalesce(quota.period, 'month') as period
      from meters m
      left join quota on quota.meter = m.meter
    ),
    win as (
      select p.period, w.starts_at, w.ends_at
      from (select distinct chosen.period from chosen) p
      cross join lateral ${fn("usage_window")}(usage_overview.tenant, p.period) w
    ),
    used as (
      select ch.meter, coalesce(sum(c.${cc("value")}), 0)::numeric as used
      from chosen ch
      join win w on w.period = ch.period
      left join ${counters} c
        on c.${cc("tenant")} = usage_overview.tenant
        and c.${cc("meter")} = ch.meter
        and c.${cc("day")} >= (w.starts_at at time zone 'utc')::date
        and c.${cc("day")} < greatest((w.ends_at at time zone 'utc')::date, (w.starts_at at time zone 'utc')::date + 1)
      group by ch.meter
    ),
    catalog as (
      select ${fn("usage_meters")}() as meters
    )
    select coalesce(jsonb_agg(
      jsonb_build_object(
        'meter', ch.meter,
        'used', u.used,
        'limit', ch.quota_limit,
        'remaining', case
          when ch.quota_limit is null then null
          else greatest(ch.quota_limit - u.used, 0)
        end,
        'unlimited', ch.quota_period is not null and ch.quota_limit is null,
        'period', ch.period,
        'resets_at', w.ends_at,
        'starts_at', w.starts_at
      ) || coalesce(catalog.meters -> ch.meter, '{}'::jsonb)
      order by ch.meter
    ), '[]'::jsonb)
    from chosen ch
    join used u on u.meter = ch.meter
    join win w on w.period = ch.period
    cross join catalog
  );
end;
$$;

-- For policies: whether quantity more fits the tenant's quota. False for a
-- caller outside the tenant, so it can't probe another tenant's usage.
--   with check (better_supabase.within_quota(organization_id, 'projects'))
create or replace function ${fn("within_quota")}(tenant ${id}, meter text, quantity bigint default 1)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  quota record;
begin
  if not ${member("tenant")} then
    return false;
  end if;
  select * into quota from ${fn("usage_quota")}(tenant, meter);
  if quota.quota_limit is null then
    return true;
  end if;
  return ${fn("usage_used")}(tenant, meter, quota.period) + quantity <= quota.quota_limit;
end;
$$;

-- Adds quantity once per idempotency key, for usage.record or the service
-- role. Returns { recorded, used, today }: recorded is false for a key seen
-- before, used is the usage in the quota's period and today the UTC day's. With options.history, also keeps
-- who (the caller, or actor for the service role) and what (source,
-- metadata) used it.
create or replace function ${fn("record_usage")}(
  tenant ${id},
  meter text,
  quantity numeric default 1,
  idempotency_key text default null,
  source text default null,
  metadata jsonb default null,
  actor uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  today date := (now() at time zone 'utc')::date;
  v_today numeric;
  v_period text;
begin
  if not ${canRecord("tenant")} then
    ${fail("USAGE_FORBIDDEN", "Not allowed to record usage in this tenant")}
  end if;
  if quantity is null or quantity < 0 then
    ${fail("USAGE_QUANTITY", "quantity must be zero or more", "22023")}
  end if;${meterCheck}
  if idempotency_key is not null then
    ${requireTouched(
      `insert into ${events} (${ec("tenant")}, ${ec("meter")}, ${ec("key")}, ${ec("quantity")})
    values (tenant, meter, idempotency_key, quantity)
    on conflict do nothing;`,
      `return ${outcome("false")};`,
      4,
    )}
  end if;
  insert into ${counters} as c (${cc("tenant")}, ${cc("meter")}, ${cc("day")}, ${cc("value")})
  values (tenant, meter, today, quantity)
  on conflict (${cc("tenant")}, ${cc("meter")}, ${cc("day")}) do update
    set ${cc("value")} = c.${cc("value")} + excluded.${cc("value")}${counterTouch}
  returning c.${cc("value")} into v_today;${
    keepHistory
      ? `
  insert into ${history} (${historyColumns.map(hc).join(", ")})
  values (tenant, meter, quantity,
    ${[
      historyValues("record_usage")["actor"]!,
      historyColumns
        .slice(4)
        .map((column) => historyValues("record_usage")[column]!)
        .join(", "),
    ]
      .filter((line) => line !== "")
      .join(",\n    ")});`
      : ""
  }
  v_period := coalesce((select q.period from ${fn("usage_quota")}(tenant, meter) q), 'month');
  return jsonb_build_object(
    'recorded', true,
    'used', case when v_period = 'day' then v_today else ${fn("usage_used")}(tenant, meter, v_period) end,
    'today', v_today
  );
end;
$$;

-- Like record_usage, but first checks the quota and raises quota_exceeded
-- (SQLSTATE BSQ29) without recording when quantity does not fit. A transaction
-- lock per tenant and meter, not today's counter row, serializes the calls, so
-- calls on either side of UTC midnight cannot both take the last unit.
create or replace function ${fn("consume_quota")}(
  tenant ${id},
  meter text,
  quantity numeric default 1,
  idempotency_key text default null,
  source text default null,
  metadata jsonb default null,
  actor uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  today date := (now() at time zone 'utc')::date;
  quota record;
  used numeric;
  v_today numeric;
  v_period text;
  win record;
begin
  if not ${canRecord("tenant")} then
    ${fail("USAGE_FORBIDDEN", "Not allowed to record usage in this tenant")}
  end if;
  if quantity is null or quantity < 0 then
    ${fail("USAGE_QUANTITY", "quantity must be zero or more", "22023")}
  end if;${meterCheck}
  perform pg_advisory_xact_lock(hashtext('better_supabase.consume_quota'), hashtext(tenant::text || '/' || meter));
  if idempotency_key is not null and exists (
    select 1 from ${events} e
    where e.${ec("tenant")} = consume_quota.tenant and e.${ec("meter")} = consume_quota.meter and e.${ec("key")} = consume_quota.idempotency_key
  ) then
    return ${outcome("false")};
  end if;
  select * into quota from ${fn("usage_quota")}(tenant, meter);
  v_period := coalesce(quota.period, 'month');
  if quota.quota_limit is not null then
    used := ${fn("usage_used")}(tenant, meter, v_period);
    if used + quantity > quota.quota_limit then
      select * into win from ${fn("usage_window")}(tenant, v_period);
      raise exception 'Quota for % exceeded', meter using
        errcode = 'BSQ29',
        hint = 'QUOTA_EXCEEDED',
        detail = jsonb_build_object(
          'meter', meter,
          'limit', quota.quota_limit,
          'used', used,
          'retry_after', greatest(1, ceil(extract(epoch from win.ends_at - now()))::integer)
        )::text;
    end if;
  end if;
  if idempotency_key is not null then
    insert into ${events} (${ec("tenant")}, ${ec("meter")}, ${ec("key")}, ${ec("quantity")})
    values (tenant, meter, idempotency_key, quantity)
    on conflict do nothing;
  end if;
  insert into ${counters} as c (${cc("tenant")}, ${cc("meter")}, ${cc("day")}, ${cc("value")})
  values (tenant, meter, today, quantity)
  on conflict (${cc("tenant")}, ${cc("meter")}, ${cc("day")}) do update
    set ${cc("value")} = c.${cc("value")} + excluded.${cc("value")}${counterTouch}
  returning c.${cc("value")} into v_today;${
    keepHistory
      ? `
  insert into ${history} (${historyColumns.map(hc).join(", ")})
  values (tenant, meter, quantity,
    ${[
      historyValues("consume_quota")["actor"]!,
      historyColumns
        .slice(4)
        .map((column) => historyValues("consume_quota")[column]!)
        .join(", "),
    ]
      .filter((line) => line !== "")
      .join(",\n    ")});`
      : ""
  }
  return jsonb_build_object(
    'recorded', true,
    'used', case
      when used is not null then used + quantity
      when v_period = 'day' then v_today
      else ${fn("usage_used")}(tenant, meter, v_period)
    end,
    'today', v_today
  );
end;
$$;

-- Records several meters at once, all or none: entries is [{ meter, quantity }],
-- each checked against its quota first when check is true (a quota_exceeded
-- on one records nothing). idempotency_key is per batch. Returns { recorded,
-- used: { meter: usage in its quota period }, today: { meter: today's usage } }.
create or replace function ${fn("record_usage_batch")}(
  tenant ${id},
  entries jsonb,
  idempotency_key text default null,
  "check" boolean default false,
  source text default null,
  metadata jsonb default null,
  actor uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  entry jsonb;
  outcome jsonb;
  recorded boolean := false;
  used jsonb := '{}';
  today_used jsonb := '{}';
begin
  -- A JSON text of the array, as a transport that sends arrays as text passes it.
  if jsonb_typeof(entries) = 'string' then
    entries := (entries #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(entries) <> 'array' or jsonb_array_length(entries) = 0 then
    ${fail("USAGE_ENTRIES", "entries must be a non-empty array of { meter, quantity }", "22023")}
  end if;
  for entry in select value from jsonb_array_elements(entries) loop
    if jsonb_typeof(entry -> 'meter') <> 'string' then
      ${fail("USAGE_ENTRIES", "Every entry needs a meter", "22023")}
    end if;
    if record_usage_batch."check" then
      outcome := ${fn("consume_quota")}(tenant, entry ->> 'meter', coalesce((entry ->> 'quantity')::numeric, 1),
        case when idempotency_key is null then null else idempotency_key || ':' || (entry ->> 'meter') end,
        source, metadata, actor);
    else
      outcome := ${fn("record_usage")}(tenant, entry ->> 'meter', coalesce((entry ->> 'quantity')::numeric, 1),
        case when idempotency_key is null then null else idempotency_key || ':' || (entry ->> 'meter') end,
        source, metadata, actor);
    end if;
    recorded := recorded or (outcome ->> 'recorded')::boolean;
    used := used || jsonb_build_object(entry ->> 'meter', outcome -> 'used');
    today_used := today_used || jsonb_build_object(entry ->> 'meter', outcome -> 'today');
  end loop;
  return jsonb_build_object('recorded', recorded, 'used', used, 'today', today_used);
end;
$$;

-- Server-side, for reportUsageToStripe: counters with unreported usage, with
-- the quota that includes some of it (included, null without a quota) and the
-- usage of the earlier days of that quota's window (window_before), so the
-- report can send only the overage. skip_meters and skip_tenants leave out
-- counters the report can't send yet, so they don't fill every batch.
create or replace function ${fn("unreported_usage")}(
  max_rows integer default 500,
  skip_meters text[] default '{}',
  skip_tenants ${id}[] default '{}'
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
${
  hasCounter("reported")
    ? `  with c as materialized (
    select * from ${counters} c
    where c.${cc("value")} > c.${cc("reported")}
      and c.${cc("meter")} <> all (coalesce(unreported_usage.skip_meters, '{}'))
      and c.${cc("tenant")} <> all (coalesce(unreported_usage.skip_tenants, '{}'))
    order by c.${cc("day")}
    limit max_rows
  ),
  tenants as materialized (
    select t.tenant${entitled ? `, ${ctx.entitlements("t.tenant")}::text[] as entitled` : ""}${planKeys === "" ? "" : ", better_supabase.tenant_plans(t.tenant)::text[] as plans"}
    from (select distinct c.${cc("tenant")} as tenant from c) t
  ),
  quota as materialized (
    select distinct on (p.tenant, p.meter) p.tenant, p.meter, q.${qc("limit")} as quota_limit, ${quotaPeriod("q")} as period
    from (select distinct c.${cc("tenant")} as tenant, c.${cc("meter")} as meter from c) p
    join tenants t on t.tenant = p.tenant
    join ${quotas} q on q.${qc("meter")} = p.meter
      and (q.${qc("tenant")} = p.tenant or (q.${qc("tenant")} is null and (q.${qc("plan")} = '*'${entitled ? ` or q.${qc("plan")} = any (t.entitled)` : ""}${planKeys === "" ? "" : ` or q.${qc("plan")} = any (t.plans)`})))
    order by p.tenant, p.meter, (q.${qc("tenant")} is not null) desc, q.${qc("limit")} desc nulls first
  ),
  win as materialized (
    select d.tenant, d.period, d.day, ${fn("usage_window_start")}(d.tenant, d.period, d.day) as since
    from (
      select distinct c.${cc("tenant")} as tenant, q.period, c.${cc("day")} as day
      from c
      left join quota q on q.tenant = c.${cc("tenant")} and q.meter = c.${cc("meter")}
    ) d
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'organization_id', c.${cc("tenant")},
    'meter', c.${cc("meter")},
    'day', c.${cc("day")},
    'value', c.${cc("value")},
    'reported_value', c.${cc("reported")},
    'included', q.quota_limit,
    'unlimited', q.period is not null and q.quota_limit is null,
    'window_before', (
      select coalesce(sum(o.${cc("value")}), 0)
      from ${counters} o
      where o.${cc("tenant")} = c.${cc("tenant")} and o.${cc("meter")} = c.${cc("meter")}
        and o.${cc("day")} < c.${cc("day")}
        and o.${cc("day")} >= w.since
    )
  ) order by c.${cc("day")}, c.${cc("meter")}), '[]'::jsonb)
  from c
  left join quota q on q.tenant = c.${cc("tenant")} and q.meter = c.${cc("meter")}
  join win w on w.tenant = c.${cc("tenant")} and w.period is not distinct from q.period and w.day = c.${cc("day")}`
    : "  select '[]'::jsonb"
}
$$;

-- Marks a counter as reported up to value; never moves it backwards.
create or replace function ${fn("mark_usage_reported")}(tenant ${id}, meter text, day date, value numeric)
returns boolean
language sql
security definer
set search_path = ''
as $$
${
  hasCounter("reported")
    ? `  with updated as (
    update ${counters} c set ${cc("reported")} = greatest(c.${cc("reported")}, mark_usage_reported.value)
    where c.${cc("tenant")} = mark_usage_reported.tenant
      and c.${cc("meter")} = mark_usage_reported.meter
      and c.${cc("day")} = mark_usage_reported.day
    returning 1
  )
  select exists (select 1 from updated)`
    : "  select false"
}
$$;

create or replace function ${fn("reportable_usage")}(
  max_rows integer default 500,
  meters text[] default null,
  tenants ${id}[] default null,
  max_age_days integer default ${REPORT_MAX_AGE_DAYS}
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
${
  hasCounter("reported")
    ? `declare
  oldest date := current_date - greatest(coalesce(reportable_usage.max_age_days, ${REPORT_MAX_AGE_DAYS}), 0);
  report jsonb;
begin${
        stripeCustomer
          ? ""
          : `
  if reportable_usage.tenants is null then
    ${fail("USAGE_TENANTS_REQUIRED", "Without the entitlements customer source or the billing block, pass the tenants to report", "22023")}
  end if;`
      }
  with pending as materialized (
    select c.${cc("tenant")} as tenant, c.${cc("meter")} as meter
    from ${counters} c
    where c.${cc("value")} > c.${cc("reported")}
      and c.${cc("day")} >= oldest
  ),
  payer as materialized (
    select p.tenant, ${stripeCustomer ? `case when reportable_usage.tenants is null then ${stripeCustomer} end` : "null::text"} as customer
    from (select distinct pending.tenant from pending) p
  ),
  eligible as materialized (
    select payer.tenant, payer.customer
    from payer
    where case
      when reportable_usage.tenants is null then payer.customer is not null
      else payer.tenant = any (reportable_usage.tenants)
    end
  ),
  c as materialized (
    select c.*, e.customer as stripe_customer
    from ${counters} c
    join eligible e on e.tenant = c.${cc("tenant")}
    where c.${cc("value")} > c.${cc("reported")}
      and c.${cc("day")} >= oldest
      and (reportable_usage.meters is null or c.${cc("meter")} = any (reportable_usage.meters))
    order by c.${cc("day")}
    limit greatest(coalesce(reportable_usage.max_rows, 500), 0)
  ),
  billed as materialized (
    select b.tenant${entitled ? `, ${ctx.entitlements("b.tenant")}::text[] as entitled` : ""}${planKeys === "" ? "" : ", better_supabase.tenant_plans(b.tenant)::text[] as plans"}
    from (select distinct c.${cc("tenant")} as tenant from c) b
  ),
  quota as materialized (
    select distinct on (p.tenant, p.meter) p.tenant, p.meter, q.${qc("limit")} as quota_limit, ${quotaPeriod("q")} as period
    from (select distinct c.${cc("tenant")} as tenant, c.${cc("meter")} as meter from c) p
    join billed t on t.tenant = p.tenant
    join ${quotas} q on q.${qc("meter")} = p.meter
      and (q.${qc("tenant")} = p.tenant or (q.${qc("tenant")} is null and (q.${qc("plan")} = '*'${entitled ? ` or q.${qc("plan")} = any (t.entitled)` : ""}${planKeys === "" ? "" : ` or q.${qc("plan")} = any (t.plans)`})))
    order by p.tenant, p.meter, (q.${qc("tenant")} is not null) desc, q.${qc("limit")} desc nulls first
  ),
  win as materialized (
    select d.tenant, d.period, d.day, ${fn("usage_window_start")}(d.tenant, d.period, d.day) as since
    from (
      select distinct c.${cc("tenant")} as tenant, q.period, c.${cc("day")} as day
      from c
      left join quota q on q.tenant = c.${cc("tenant")} and q.meter = c.${cc("meter")}
    ) d
  ),
  verdict as materialized (
    select p.tenant, p.meter,
      (reportable_usage.meters is null or p.meter = any (reportable_usage.meters)) as meter_ok,
      exists (select 1 from eligible e where e.tenant = p.tenant) as tenant_ok
    from pending p
  )
  select jsonb_build_object(
    'rows', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'organization_id', c.${cc("tenant")},
        'meter', c.${cc("meter")},
        'day', c.${cc("day")},
        'value', c.${cc("value")},
        'reported_value', c.${cc("reported")},
        'customer', c.stripe_customer,
        'included', q.quota_limit,
        'unlimited', q.period is not null and q.quota_limit is null,
        'window_before', (
          select coalesce(sum(o.${cc("value")}), 0)
          from ${counters} o
          where o.${cc("tenant")} = c.${cc("tenant")} and o.${cc("meter")} = c.${cc("meter")}
            and o.${cc("day")} < c.${cc("day")}
            and o.${cc("day")} >= w.since
        )
      ) order by c.${cc("day")}, c.${cc("meter")}), '[]'::jsonb)
      from c
      left join quota q on q.tenant = c.${cc("tenant")} and q.meter = c.${cc("meter")}
      join win w on w.tenant = c.${cc("tenant")} and w.period is not distinct from q.period and w.day = c.${cc("day")}
    ),
    'skipped', (select count(*) from verdict v where not (v.meter_ok and v.tenant_ok)),
    'skippedMeters', (select coalesce(jsonb_agg(distinct v.meter), '[]'::jsonb) from verdict v where not v.meter_ok),
    'skippedTenants', (select count(distinct v.tenant) from verdict v where v.meter_ok and not v.tenant_ok),
    'expired', (
      select count(*) from ${counters} c
      where c.${cc("value")} > c.${cc("reported")}
        and c.${cc("day")} < oldest
    )
  )
  into report;
  return report;
end;`
    : `begin
  return jsonb_build_object('rows', '[]'::jsonb, 'skipped', 0, 'skippedMeters', '[]'::jsonb, 'skippedTenants', 0, 'expired', 0);
end;`
}
$$;

create or replace function ${fn("unreported_usage_scope")}(max_age_days integer default ${REPORT_MAX_AGE_DAYS})
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
${
  hasCounter("reported")
    ? `  with pending as materialized (
    select c.${cc("tenant")} as tenant, c.${cc("meter")} as meter, c.${cc("day")} as day
    from ${counters} c
    where c.${cc("value")} > c.${cc("reported")}
      and c.${cc("day")} >= current_date - greatest(coalesce(unreported_usage_scope.max_age_days, ${REPORT_MAX_AGE_DAYS}), 0)
  )
  select jsonb_build_object(
    'meters', (select coalesce(jsonb_agg(distinct p.meter), '[]'::jsonb) from pending p),
    'tenants', (
      select coalesce(jsonb_agg(t.tenant order by t.first, t.tenant), '[]'::jsonb)
      from (select p.tenant, min(p.day) as first from pending p group by p.tenant) t
    )
  )`
    : "  select jsonb_build_object('meters', '[]'::jsonb, 'tenants', '[]'::jsonb)"
}
$$;

create or replace function ${fn("mark_usage_reported_batch")}(entries jsonb)
returns integer
language sql
security definer
set search_path = ''
as $$
${
  hasCounter("reported")
    ? `  with e as (
    select x.organization_id as tenant, x.meter, x.day, max(x.value) as value
    from jsonb_to_recordset(
      case when jsonb_typeof(mark_usage_reported_batch.entries) = 'string'
        then (mark_usage_reported_batch.entries #>> '{}')::jsonb
        else mark_usage_reported_batch.entries
      end
    ) as x(organization_id ${id}, meter text, day date, value numeric)
    group by x.organization_id, x.meter, x.day
  ),
  updated as (
    update ${counters} c set ${cc("reported")} = greatest(c.${cc("reported")}, e.value)
    from e
    where c.${cc("tenant")} = e.tenant
      and c.${cc("meter")} = e.meter
      and c.${cc("day")} = e.day
    returning 1
  )
  select count(*)::integer from updated`
    : "  select 0"
}
$$;

${usageHistorySql(ctx, { canRead, partitioned })}
-- Deletes up to batch idempotency keys older than older_than; returns how
-- many. A retry with a purged key counts again, so keep them longer than
-- any client retries.
create or replace function ${fn("purge_usage_events")}(older_than interval default '30 days', batch integer default 10000)
returns integer
language sql
security definer
set search_path = ''
as $$
  with gone as (
    delete from ${events} x
    where (x.${ec("tenant")}, x.${ec("meter")}, x.${ec("key")}) in (
      select e.${ec("tenant")}, e.${ec("meter")}, e.${ec("key")} from ${events} e
      where e.${ec("recordedAt")} < now() - coalesce(older_than, '30 days')
      order by e.${ec("recordedAt")} limit coalesce(batch, 10000)
    )
    returning 1
  )
  select count(*)::integer from gone
$$;

-- Durable metering leases: start records a positive cap and expiry without
-- charging or reserving quota; settle or the expiry sweep records once via
-- record_usage.
create table if not exists ${leases} (
  ${lc("id")} uuid primary key default gen_random_uuid(),
  ${lc("tenant")} ${id} not null,
  ${lc("meter")} text not null check (${lc("meter")} ~ ${METER}),
  ${lc("key")} text not null check (length(${lc("key")}) between 1 and 255),
  ${lc("cap")} bigint not null check (${lc("cap")} > 0),
  ${lc("status")} text not null default 'open' check (${statesCheck(ctx, USAGE_MACHINES, "leases")}),
  ${lc("settledQuantity")} bigint check (${lc("settledQuantity")} is null or ${lc("settledQuantity")} >= 0),
  ${lc("startedAt")} timestamptz not null default now(),
  ${lc("expiresAt")} timestamptz not null check (${lc("expiresAt")} > ${lc("startedAt")}),
  ${lc("settledAt")} timestamptz,
  ${lc("source")} text,
  ${lc("metadata")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${lc("metadata")}) = 'object'),
  ${lc("actor")} uuid references auth.users (id) on delete set null,
  unique (${lc("tenant")}, ${lc("meter")}, ${lc("key")})
);
${
  ctx.owns("leases")
    ? ""
    : `create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("leases").name}_key_key`)} on ${leases} (${lc("tenant")}, ${lc("meter")}, ${lc("key")});\n`
}create index if not exists usage_leases_open_expires_idx on ${leases} (${lc("expiresAt")}) where ${lc("status")} = 'open';
create index if not exists usage_leases_actor_idx on ${leases} (${lc("actor")}) where ${lc("actor")} is not null;
${lockTable(leases)}

-- Opens a durable metering lease for an additive counter meter (service role).
-- Does not charge or reserve quota. Retrying with the same (tenant, meter,
-- idempotency_key) returns the original lease without extending its expiry.
create or replace function ${fn("start_usage_lease")}(
  tenant ${id},
  meter text,
  cap_quantity bigint,
  expires_at timestamptz,
  idempotency_key text,
  source text default null,
  metadata jsonb default null,
  actor uuid default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${leases}%rowtype;
  v_created boolean := false;
begin
  if not ${SERVICE_CALLER} then
    ${fail("USAGE_FORBIDDEN", "Only the service role may start usage leases")}
  end if;
  if cap_quantity is null or cap_quantity <= 0 then
    ${fail("USAGE_LEASE_CAP", "cap_quantity must be greater than zero", "22023")}
  end if;
  if expires_at is null or expires_at <= now() then
    ${fail("USAGE_LEASE_EXPIRY", "expires_at must be in the future", "22023")}
  end if;
  if idempotency_key is null or length(btrim(idempotency_key)) = 0 or length(idempotency_key) > 255 then
    ${fail("USAGE_LEASE_KEY", "idempotency_key must be between 1 and 255 characters", "22023")}
  end if;${meterCheck}
  if coalesce(${fn("usage_meters")}() -> meter ->> 'kind', 'counter') <> 'counter' then
    ${fail("USAGE_LEASE_METER_KIND", "Usage leases apply only to additive counter meters", "22023")}
  end if;
  insert into ${leases} (${lc("tenant")}, ${lc("meter")}, ${lc("key")}, ${lc("cap")}, ${lc("expiresAt")}, ${lc("source")}, ${lc("metadata")}, ${lc("actor")})
  values (tenant, meter, idempotency_key, cap_quantity, expires_at, source, coalesce(metadata, '{}'::jsonb), actor)
  on conflict (${lc("tenant")}, ${lc("meter")}, ${lc("key")}) do nothing
  returning * into v_row;
  if found then
    v_created := true;
  else
    select * into v_row from ${leases} x
    where x.${lc("tenant")} = start_usage_lease.tenant
      and x.${lc("meter")} = start_usage_lease.meter
      and x.${lc("key")} = start_usage_lease.idempotency_key;
  end if;
  return jsonb_build_object(
    'id', v_row.${lc("id")},
    'organization_id', v_row.${lc("tenant")},
    'meter', v_row.${lc("meter")},
    'idempotency_key', v_row.${lc("key")},
    'cap_quantity', v_row.${lc("cap")},
    'status', v_row.${lc("status")},
    'settled_quantity', v_row.${lc("settledQuantity")},
    'started_at', v_row.${lc("startedAt")},
    'expires_at', v_row.${lc("expiresAt")},
    'settled_at', v_row.${lc("settledAt")},
    'created', v_created
  );
end;
$$;

-- Settles an open usage lease in one transaction (service role). Locks the
-- lease first, then checks database time: before expires_at it records
-- actual_quantity (0..cap_quantity); at or after expires_at it records
-- cap_quantity even if the sweep has not run. Replays return the stored outcome.
create or replace function ${fn("settle_usage_lease")}(
  lease_id uuid,
  actual_quantity bigint default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${leases}%rowtype;
  v_now timestamptz;
  v_charge bigint;
  v_status text;
  v_recorded jsonb;
begin
  if not ${SERVICE_CALLER} then
    ${fail("USAGE_FORBIDDEN", "Only the service role may settle usage leases")}
  end if;
  ${loadRecordUnguarded(
    `select * into v_row from ${leases} x where x.${lc("id")} = settle_usage_lease.lease_id for update;`,
    fail("USAGE_LEASE_NOT_FOUND", "Usage lease not found", "P0002"),
    "service caller",
  )}
  if v_row.${lc("status")} <> 'open' then
    return jsonb_build_object(
      'id', v_row.${lc("id")},
      'organization_id', v_row.${lc("tenant")},
      'meter', v_row.${lc("meter")},
      'idempotency_key', v_row.${lc("key")},
      'cap_quantity', v_row.${lc("cap")},
      'status', v_row.${lc("status")},
      'settled_quantity', v_row.${lc("settledQuantity")},
      'started_at', v_row.${lc("startedAt")},
      'expires_at', v_row.${lc("expiresAt")},
      'settled_at', v_row.${lc("settledAt")},
      'settled', false
    );
  end if;
  v_now := now();
  if v_now >= v_row.${lc("expiresAt")} then
    v_charge := v_row.${lc("cap")};
    v_status := 'expired';
  else
    if settle_usage_lease.actual_quantity is null or settle_usage_lease.actual_quantity < 0 or settle_usage_lease.actual_quantity > v_row.${lc("cap")} then
      ${fail("USAGE_LEASE_QUANTITY", "actual_quantity must be between 0 and cap_quantity", "22023")}
    end if;
    v_charge := settle_usage_lease.actual_quantity;
    v_status := 'settled';
  end if;
  v_recorded := ${fn("record_usage")}(
    v_row.${lc("tenant")},
    v_row.${lc("meter")},
    v_charge,
    'lease:' || v_row.${lc("id")}::text,
    v_row.${lc("source")},
    v_row.${lc("metadata")} || jsonb_build_object('lease_id', v_row.${lc("id")}, 'lease_status', v_status),
    v_row.${lc("actor")}
  );
  update ${leases} x set
    ${lc("status")} = v_status,
    ${lc("settledQuantity")} = v_charge,
    ${lc("settledAt")} = v_now
  where x.${lc("id")} = v_row.${lc("id")}
  returning * into v_row;
  return jsonb_build_object(
    'id', v_row.${lc("id")},
    'organization_id', v_row.${lc("tenant")},
    'meter', v_row.${lc("meter")},
    'idempotency_key', v_row.${lc("key")},
    'cap_quantity', v_row.${lc("cap")},
    'status', v_row.${lc("status")},
    'settled_quantity', v_row.${lc("settledQuantity")},
    'started_at', v_row.${lc("startedAt")},
    'expires_at', v_row.${lc("expiresAt")},
    'settled_at', v_row.${lc("settledAt")},
    'settled', true,
    'recorded', (v_recorded ->> 'recorded')::boolean,
    'used', v_recorded -> 'used',
    'today', v_recorded -> 'today'
  );
end;
$$;

-- Settles up to batch expired open leases at their cap_quantity (service role).
create or replace function ${fn("sweep_expired_usage_leases")}(batch integer default 500)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_count integer := 0;
begin
  if not ${SERVICE_CALLER} then
    ${fail("USAGE_FORBIDDEN", "Only the service role may sweep usage leases")}
  end if;
  for v_id in
    select x.${lc("id")}
    from ${leases} x
    where x.${lc("status")} = 'open' and x.${lc("expiresAt")} <= now()
    order by x.${lc("expiresAt")}
    limit least(greatest(coalesce(sweep_expired_usage_leases.batch, 500), 1), 5000)
    for update skip locked
  loop
    perform ${fn("settle_usage_lease")}(v_id, null);
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke execute on function ${fn("usage_history")}(${id}, text, integer, bigint) from public, anon;
revoke execute on function ${fn("usage_breakdown")}(${id}, text) from public, anon;
revoke execute on function ${fn("purge_usage_history")}(interval, integer) from public, anon, authenticated;
grant execute on function ${fn("usage_history")}(${id}, text, integer, bigint) to authenticated, service_role;
grant execute on function ${fn("usage_breakdown")}(${id}, text) to authenticated, service_role;
grant execute on function ${fn("purge_usage_history")}(interval, integer) to service_role;
revoke execute on function ${fn("purge_usage_events")}(interval, integer) from public, anon, authenticated;
grant execute on function ${fn("purge_usage_events")}(interval, integer) to service_role;
revoke execute on function ${fn("usage_window")}(${id}, text) from public, anon, authenticated;
revoke execute on function ${fn("usage_meters")}() from public;
grant execute on function ${fn("usage_window")}(${id}, text) to service_role;
revoke execute on function ${fn("usage_window_start")}(${id}, text, date) from public, anon, authenticated;
grant execute on function ${fn("usage_window_start")}(${id}, text, date) to service_role;
grant execute on function ${fn("usage_meters")}() to anon, authenticated, service_role;
revoke execute on function ${fn("usage_quota")}(${id}, text) from public, anon, authenticated;
revoke execute on function ${fn("usage_used")}(${id}, text, text) from public, anon, authenticated;
revoke execute on function ${fn("usage_status")}(${id}, text) from public, anon;
revoke execute on function ${fn("usage_remaining")}(${id}, text) from public, anon;
revoke execute on function ${fn("usage_overview")}(${id}) from public, anon;
grant execute on function ${fn("usage_overview")}(${id}) to authenticated, service_role;
revoke execute on function ${fn("within_quota")}(${id}, text, bigint) from public, anon;
revoke execute on function ${fn("record_usage")}(${id}, text, numeric, text, text, jsonb, uuid) from public, anon;
revoke execute on function ${fn("consume_quota")}(${id}, text, numeric, text, text, jsonb, uuid) from public, anon;
revoke execute on function ${fn("record_usage_batch")}(${id}, jsonb, text, boolean, text, jsonb, uuid) from public, anon;
grant execute on function ${fn("record_usage_batch")}(${id}, jsonb, text, boolean, text, jsonb, uuid) to authenticated, service_role;
revoke execute on function ${fn("unreported_usage")}(integer, text[], ${id}[]) from public, anon, authenticated;
revoke execute on function ${fn("mark_usage_reported")}(${id}, text, date, numeric) from public, anon, authenticated;
grant execute on function ${fn("usage_quota")}(${id}, text) to service_role;
revoke execute on function ${fn("usage_quotas_for")}(${id}[], text[]) from public, anon, authenticated;
grant execute on function ${fn("usage_quotas_for")}(${id}[], text[]) to service_role;
revoke execute on function ${fn("set_usage_quota")}(${id}, text, text, numeric, text) from public, anon, authenticated;
revoke execute on function ${fn("delete_usage_quota")}(${id}, text, text) from public, anon, authenticated;
grant execute on function ${fn("set_usage_quota")}(${id}, text, text, numeric, text) to service_role;
grant execute on function ${fn("delete_usage_quota")}(${id}, text, text) to service_role;
grant execute on function ${fn("usage_used")}(${id}, text, text) to service_role;
grant execute on function ${fn("usage_status")}(${id}, text) to authenticated, service_role;
grant execute on function ${fn("usage_remaining")}(${id}, text) to authenticated, service_role;
grant execute on function ${fn("within_quota")}(${id}, text, bigint) to authenticated, service_role;
grant execute on function ${fn("record_usage")}(${id}, text, numeric, text, text, jsonb, uuid) to authenticated, service_role;
grant execute on function ${fn("consume_quota")}(${id}, text, numeric, text, text, jsonb, uuid) to authenticated, service_role;
grant execute on function ${fn("unreported_usage")}(integer, text[], ${id}[]) to service_role;
grant execute on function ${fn("mark_usage_reported")}(${id}, text, date, numeric) to service_role;
revoke execute on function ${fn("reportable_usage")}(integer, text[], ${id}[], integer) from public, anon, authenticated;
grant execute on function ${fn("reportable_usage")}(integer, text[], ${id}[], integer) to service_role;
revoke execute on function ${fn("unreported_usage_scope")}(integer) from public, anon, authenticated;
grant execute on function ${fn("unreported_usage_scope")}(integer) to service_role;
revoke execute on function ${fn("mark_usage_reported_batch")}(jsonb) from public, anon, authenticated;
grant execute on function ${fn("mark_usage_reported_batch")}(jsonb) to service_role;
revoke execute on function ${fn("start_usage_lease")}(${id}, text, bigint, timestamptz, text, text, jsonb, uuid) from public, anon, authenticated;
grant execute on function ${fn("start_usage_lease")}(${id}, text, bigint, timestamptz, text, text, jsonb, uuid) to service_role;
revoke execute on function ${fn("settle_usage_lease")}(uuid, bigint) from public, anon, authenticated;
grant execute on function ${fn("settle_usage_lease")}(uuid, bigint) to service_role;
revoke execute on function ${fn("sweep_expired_usage_leases")}(integer) from public, anon, authenticated;
grant execute on function ${fn("sweep_expired_usage_leases")}(integer) to service_role;
${usageKindsSql(ctx)}${usageBillingSql(ctx)}`;
}

function data(ctx: BlockSqlContext): string {
  return ctx.mode === "custom" ? "" : usageRefreshSchedule(ctx);
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  return [
    ...usageKindsContract(ctx),
    ...usageBillingContract(ctx),
    { name: "usage_status", args: ["{id}", "text"], returns: "jsonb" },
    { name: "usage_remaining", args: ["{id}", "text"], returns: "jsonb" },
    { name: "usage_overview", args: ["{id}"], returns: "jsonb" },
    { name: "usage_meters", args: [], returns: "jsonb" },
    { name: "usage_window", args: ["{id}", "text"], returns: "record" },
    {
      name: "usage_window_start",
      args: ["{id}", "text", "date"],
      returns: "date",
    },
    {
      name: "within_quota",
      args: ["{id}", "text", "bigint"],
      returns: "boolean",
    },
    {
      name: "record_usage",
      args: ["{id}", "text", "numeric", "text", "text", "jsonb", "uuid"],
      returns: "jsonb",
    },
    {
      name: "consume_quota",
      args: ["{id}", "text", "numeric", "text", "text", "jsonb", "uuid"],
      returns: "jsonb",
    },
    {
      name: "record_usage_batch",
      args: ["{id}", "jsonb", "text", "boolean", "text", "jsonb", "uuid"],
      returns: "jsonb",
    },
    {
      name: "unreported_usage",
      args: ["integer", "text[]", "{id}[]"],
      returns: "jsonb",
    },
    {
      name: "usage_history",
      args: ["{id}", "text", "integer", "bigint"],
      returns: "jsonb",
    },
    { name: "usage_breakdown", args: ["{id}", "text"], returns: "jsonb" },
    { name: "usage_quotas_for", args: ["{id}[]", "text[]"], returns: "table" },
    {
      name: "set_usage_quota",
      args: ["{id}", "text", "text", "numeric", "text"],
      returns: "void",
    },
    {
      name: "delete_usage_quota",
      args: ["{id}", "text", "text"],
      returns: "boolean",
    },
    {
      name: "mark_usage_reported",
      args: ["{id}", "text", "date", "numeric"],
      returns: "boolean",
    },
    {
      name: "reportable_usage",
      args: ["integer", "text[]", "{id}[]", "integer"],
      returns: "jsonb",
    },
    { name: "unreported_usage_scope", args: ["integer"], returns: "jsonb" },
    { name: "mark_usage_reported_batch", args: ["jsonb"], returns: "integer" },
    {
      name: "start_usage_lease",
      args: [
        "{id}",
        "text",
        "bigint",
        "timestamptz",
        "text",
        "text",
        "jsonb",
        "uuid",
      ],
      returns: "jsonb",
    },
    { name: "settle_usage_lease", args: ["uuid", "bigint"], returns: "jsonb" },
    {
      name: "sweep_expired_usage_leases",
      args: ["integer"],
      returns: "integer",
    },
  ];
}

const USAGE_LEASE_STATES: readonly string[] = ["open", "settled", "expired"];

const USAGE_MACHINES: readonly BlockMachine[] = [
  {
    entity: "usage_lease",
    subject: "usage-leases",
    table: "leases",
    states: USAGE_LEASE_STATES,
    initial: ["open"],
    final: ["settled", "expired"],
    transitions: {
      settle: { from: ["open"], to: "settled" },
      expire: { from: ["open"], to: "expired" },
    },
  },
];

export const USAGE: BlockSqlDefinition = {
  contributes: USAGE_CONTRIBUTES,
  name: "usage",
  scopes: ["tenant"],
  title: "Usage metering and quotas",
  description:
    "Usage counters per tenant, meter and day with idempotent increments, quotas per tenant or plan, within_quota() for policies and consume_quota(), which raises quota_exceeded. reportable_usage() feeds reportUsageToStripe.",
  requires: ["memberships", "permissions", "housekeeping"],
  integrates: ["entitlements", "billing", "data-lifecycle", "invoices"],
  providerFunctions: ["memberIds"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 10,
  upgrades: [
    {
      from: 9,
      description:
        "Adds durable metering-only usage leases (usage_leases, start_usage_lease, settle_usage_lease and the scheduled sweep_expired_usage_leases housekeeping job).",
      sql: () => "",
    },
  ],
  names: NAMES,
  contract,
  machines: USAGE_MACHINES,
  build,
  data,
};
