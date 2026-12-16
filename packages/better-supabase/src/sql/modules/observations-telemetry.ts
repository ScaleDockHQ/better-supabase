import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { keepForOf } from "../keep-for.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { whenUntouched } from "../record-guard.ts";
import {
  conflict,
  defaultPartition,
  defaultPartitionName,
  dropExpiredPartitions,
  fail,
  lockTable,
  MONTHLY_PARTITIONS,
  PARTITION_VARIABLES,
  registerPartitions,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
} from "../shared.ts";
import { sqlList } from "./observations-shared.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The most points one `ingest_telemetry` call takes. */
const MAX_POINTS = 5000;

/** The most points, buckets or latest values one read returns. */
const MAX_ROWS = 10_000;

/** How long a batch key answers again. The points' own key has no such limit. */
const BATCH_KEYS = "7 days";

/** How far ahead of the database a device's clock may be. */
const CLOCK_SKEW = "10 minutes";

/** The retention kind of data-lifecycle policies and holds. */
const KIND = "telemetry";

const BUCKETS = ["minute", "hour", "day", "week", "month"] as const;

/** `names.tables` of `options.telemetry`. */
export const TELEMETRY_TABLES = {
  points: {
    name: "telemetry_points",
    app: {},
    optionalTable: true,
    omitUnlessSet: "telemetry",
    lifecycle: { tenant: "tenant" },
    columns: {
      tenant: "tenant_id",
      device: "device",
      metric: "metric",
      observedAt: "observed_at",
      value: "value",
    },
  },
  telemetryBatches: {
    name: "telemetry_batches",
    app: {},
    optionalTable: true,
    omitUnlessSet: "telemetry",
    lifecycle: { tenant: "tenant" },
    columns: {
      tenant: "tenant_id",
      key: "key",
      hash: "hash",
      result: "result",
      createdAt: "created_at",
    },
  },
  telemetryLatest: {
    name: "telemetry_latest",
    app: {},
    optionalTable: true,
    omitUnlessSet: "telemetry",
    lifecycle: { tenant: "tenant", export: true },
    columns: {
      tenant: "tenant_id",
      device: "device",
      metric: "metric",
      observedAt: "observed_at",
      value: "value",
    },
  },
} as const;

/** How long raw points stay, or `undefined` when the option is off. */
export const telemetryKeepOf = (ctx: BlockSqlContext): string | undefined =>
  keepForOf(ctx, "telemetry", "13 months");

export function telemetryContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return telemetryKeepOf(ctx) === undefined
    ? []
    : [
        {
          name: "ingest_telemetry",
          args: ["{id}", "jsonb", "text"],
          returns: "jsonb",
        },
        {
          name: "latest_telemetry",
          args: ["{id}", "text[]"],
          returns: "jsonb",
        },
        {
          name: "telemetry_series",
          args: [
            "{id}",
            "text",
            "text",
            "timestamptz",
            "timestamptz",
            "text",
            "integer",
          ],
          returns: "jsonb",
        },
        { name: "purge_telemetry", args: [], returns: "integer" },
      ];
}

/**
 * Raw points from devices, apart from the observations of a record: a narrow
 * table without definitions, flags, events or audit rows, so a point costs one
 * index entry. Empty without `options.telemetry`.
 */
export function telemetrySql(ctx: BlockSqlContext): string {
  const keep = telemetryKeepOf(ctx);

  if (keep === undefined) {
    return "";
  }

  for (const table of Object.keys(TELEMETRY_TABLES)) {
    if (!ctx.owns(table)) {
      throw new TypeError(
        `blocks.observations.tables.${table} can't be mapped: the module partitions its telemetry tables itself`,
      );
    }
  }

  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const points = ctx.table("points");
  const batches = ctx.table("telemetryBatches");
  const latest = ctx.table("telemetryLatest");
  const p = (column: string): string => ctx.col("points", column);
  const b = (column: string): string => ctx.col("telemetryBatches", column);
  const l = (column: string): string => ctx.col("telemetryLatest", column);
  const read = ctx.permission("read", moduleOperations("observations").read);
  const fallback = defaultPartitionName(ctx.tableName("points"));

  const name = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, tenant: string): string =>
    renderPolicy(
      makePolicy({
        table: ctx.table(logical),
        name: name(logical, "read"),
        command: "select",
        roles: ["authenticated"],
        using: ctx.scope.check(tenant, read),
      }),
      { target: ctx.table(logical) },
    );

  const invalid = (message: string): string =>
    fail("TELEMETRY_INVALID", message, "22023");

  const text = (column: string, max: number): string =>
    `${column} text not null check (length(${column}) between 1 and ${String(max)})`;

  const inRange = `x.${p("tenant")} = telemetry_series.tenant and x.${p("device")} = telemetry_series.device
      and x.${p("metric")} = telemetry_series.metric and x.${p("observedAt")} >= telemetry_series.since
      and x.${p("observedAt")} < telemetry_series.until`;

  return `

-- Raw telemetry (options.telemetry): one row per device, metric and time. A
-- point that arrives twice is kept once, and a whole month past retention goes
-- as one dropped partition.
create table if not exists ${points} (
  ${p("tenant")} ${idType} not null,
  ${text(p("device"), 200)},
  ${text(p("metric"), 200)},
  ${p("observedAt")} timestamptz not null,
  ${p("value")} double precision not null,
  primary key (${p("tenant")}, ${p("device")}, ${p("metric")}, ${p("observedAt")})
) partition by range (${p("observedAt")});
${defaultPartition(points, fallback)}
-- Points arrive roughly in time order, so a BRIN index finds a time range over
-- all devices for a few kilobytes a month.
create index if not exists ${name("points", "observed_at_idx")} on ${points} using brin (${p("observedAt")}) with (autosummarize = on);
${lockTable(points, { read: true })}
${readPolicy("points", p("tenant"))}

${MONTHLY_PARTITIONS}
${registerPartitions(points)}

create table if not exists ${batches} (
  ${b("tenant")} ${idType} not null,
  ${text(b("key"), 200)},
  ${b("hash")} text not null,
  ${b("result")} jsonb,
  ${b("createdAt")} timestamptz not null default now(),
  primary key (${b("tenant")}, ${b("key")})
);
create index if not exists ${name("telemetryBatches", "created_at_idx")} on ${batches} (${b("createdAt")});
${lockTable(batches)}

create table if not exists ${latest} (
  ${l("tenant")} ${idType} not null,
  ${text(l("device"), 200)},
  ${text(l("metric"), 200)},
  ${l("observedAt")} timestamptz not null,
  ${l("value")} double precision not null,
  primary key (${l("tenant")}, ${l("device")}, ${l("metric")})
);
${lockTable(latest, { read: true })}
${readPolicy("telemetryLatest", l("tenant"))}

-- Stores a batch of {device, metric, value, at} for the service role. The same
-- batch_key answers what the first call answered, with replayed. A point
-- stored before counts as duplicates, and one further ahead than
-- ${CLOCK_SKEW} or older than the retention as skipped. Returns {inserted,
-- duplicates, skipped, replayed}.
create or replace function ${fn("ingest_telemetry")}(tenant ${idType}, points jsonb, batch_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hash text;
  v_batch ${batches}%rowtype;
  v_total integer;
  v_kept integer;
  v_inserted integer;
  v_result jsonb;
  v_from timestamptz := now() - ${ctx.retention(KIND, "ingest_telemetry.tenant", `interval '${keep}'`)};
  v_until timestamptz := now() + interval '${CLOCK_SKEW}';
begin
  if not ${SERVICE_CALLER} then
    ${fail("TELEMETRY_FORBIDDEN", "only the service role ingests telemetry")}
  end if;
  if ingest_telemetry.tenant is null or jsonb_typeof(ingest_telemetry.points) is distinct from 'array' then
    ${invalid("telemetry needs a tenant and a list of points")}
  end if;
  v_total := jsonb_array_length(ingest_telemetry.points);
  if v_total > ${String(MAX_POINTS)} then
    ${invalid(`a batch holds at most ${String(MAX_POINTS)} points`)}
  end if;
  if ingest_telemetry.batch_key is not null then
    if length(ingest_telemetry.batch_key) not between 1 and 200 then
      ${invalid("a batch key has 1 to 200 characters")}
    end if;
    v_hash := md5(ingest_telemetry.points::text);
    -- Waits for a call with the same key that is still running.
    ${whenUntouched(
      `insert into ${batches} (${b("tenant")}, ${b("key")}, ${b("hash")})
    values (ingest_telemetry.tenant, ingest_telemetry.batch_key, v_hash)
    on conflict do nothing;`,
      `select * into v_batch from ${batches} x
      where x.${b("tenant")} = ingest_telemetry.tenant and x.${b("key")} = ingest_telemetry.batch_key;
      if v_batch.${b("hash")} <> v_hash then
        ${conflict("TELEMETRY_BATCH_REUSED", "this batch key was used for other points")}
      end if;
      return v_batch.${b("result")} || jsonb_build_object('replayed', true);`,
      4,
    )}
  end if;
  begin
    if exists (
      select 1 from jsonb_to_recordset(ingest_telemetry.points) as i(device text, metric text, value double precision, at timestamptz)
      where coalesce(length(i.device), 0) not between 1 and 200 or coalesce(length(i.metric), 0) not between 1 and 200
        or i.value is null or i.value in ('NaN', 'Infinity', '-Infinity') or i.at is null or not isfinite(i.at)
    ) then
      ${invalid("a point has a device, a metric, a number as value and a time as at")}
    end if;
  exception when data_exception then
    ${invalid("a point has a device, a metric, a number as value and a time as at")}
  end;
  with kept as materialized (
    select i.device, i.metric, i.at, i.value
    from jsonb_to_recordset(ingest_telemetry.points) as i(device text, metric text, value double precision, at timestamptz)
    where i.at >= v_from and i.at <= v_until
  ),
  added as (
    insert into ${points} (${p("tenant")}, ${p("device")}, ${p("metric")}, ${p("observedAt")}, ${p("value")})
    select ingest_telemetry.tenant, k.device, k.metric, k.at, k.value from kept k
    order by k.device, k.metric, k.at
    on conflict do nothing
    returning ${p("device")} as device, ${p("metric")} as metric, ${p("observedAt")} as at, ${p("value")} as value
  ),
  newest as (
    -- In key order, so two batches never wait for each other.
    insert into ${latest} as x (${l("tenant")}, ${l("device")}, ${l("metric")}, ${l("observedAt")}, ${l("value")})
    select distinct on (a.device, a.metric) ingest_telemetry.tenant, a.device, a.metric, a.at, a.value
    from added a
    order by a.device, a.metric, a.at desc
    on conflict (${l("tenant")}, ${l("device")}, ${l("metric")}) do update
      set ${l("observedAt")} = excluded.${l("observedAt")}, ${l("value")} = excluded.${l("value")}
      where excluded.${l("observedAt")} > x.${l("observedAt")}
  )
  select (select count(*) from kept), (select count(*) from added) into v_kept, v_inserted;
  v_result := jsonb_build_object('inserted', v_inserted, 'duplicates', v_kept - v_inserted, 'skipped', v_total - v_kept, 'replayed', false);
  if ingest_telemetry.batch_key is not null then
    update ${batches} x set ${b("result")} = v_result
    where x.${b("tenant")} = ingest_telemetry.tenant and x.${b("key")} = ingest_telemetry.batch_key;
  end if;
  return v_result;
end;
$$;
${serviceGrant(`${fn("ingest_telemetry")}(${idType}, jsonb, text)`)}

-- The latest value per device and metric the caller may read, of every device
-- or of devices.
create or replace function ${fn("latest_telemetry")}(tenant ${idType}, devices text[] default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'device', r.${l("device")}, 'metric', r.${l("metric")}, 'value', r.${l("value")}, 'at', r.${l("observedAt")}
  ) order by r.${l("device")}, r.${l("metric")}), '[]'::jsonb)
  from (
    select x.* from ${latest} x
    where x.${l("tenant")} = latest_telemetry.tenant
      and (latest_telemetry.devices is null or x.${l("device")} = any (latest_telemetry.devices))
    order by x.${l("device")}, x.${l("metric")}
    limit ${String(MAX_ROWS)}
  ) r
$$;
${userGrant(`${fn("latest_telemetry")}(${idType}, text[])`)}

-- A metric's points from since until until (excluded), oldest first. With a
-- bucket: {bucket, count, min, max, avg} per UTC bucket. When more than limit
-- fit, the newest are kept.
create or replace function ${fn("telemetry_series")}(tenant ${idType}, device text, metric text, since timestamptz, until timestamptz default now(), bucket text default null, "limit" integer default 1000)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if since is null or until is null or coalesce(bucket not in ${sqlList(BUCKETS)}, false) then
    ${invalid(`a series needs since and until; bucket is one of ${BUCKETS.join(", ")}`)}
  end if;
  if bucket is null then
    return (
      select coalesce(jsonb_agg(jsonb_build_object('at', r.at, 'value', r.value) order by r.at), '[]'::jsonb)
      from (
        select x.${p("observedAt")} as at, x.${p("value")} as value from ${points} x
        where ${inRange}
        order by x.${p("observedAt")} desc
        limit least(greatest(coalesce(telemetry_series."limit", 1000), 1), ${String(MAX_ROWS)})
      ) r
    );
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'bucket', r.at, 'count', r.total, 'min', r.lo, 'max', r.hi, 'avg', r.mean) order by r.at), '[]'::jsonb)
    from (
      select date_trunc(telemetry_series.bucket, x.${p("observedAt")}, 'UTC') as at,
        count(*) as total, min(x.${p("value")}) as lo, max(x.${p("value")}) as hi, avg(x.${p("value")}) as mean
      from ${points} x
      where ${inRange}
      group by 1
      order by 1 desc
      limit least(greatest(coalesce(telemetry_series."limit", 1000), 1), ${String(MAX_ROWS)})
    ) r
  );
end;
$$;
${userGrant(`${fn("telemetry_series")}(${idType}, text, text, timestamptz, timestamptz, text, integer)`)}

-- The telemetry job of maintenance(): makes the next months' partitions, drops
-- whole months past retention, deletes older rows elsewhere and forgets batch
-- keys after ${BATCH_KEYS}. The latest values stay.
create or replace function ${fn("purge_telemetry")}()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_purged integer := 0;
  v_rows integer;${PARTITION_VARIABLES}
begin
  perform better_supabase.ensure_partitions('${points}'::regclass, 3);
  ${dropExpiredPartitions({ table: points, cutoff: ctx.cutoff(KIND, `interval '${keep}'`), purged: "v_purged" })}
  delete from ${points} x
  where (x.tableoid, x.ctid) in (
    select d.tableoid, d.ctid from ${points} d
    where ${ctx.expired(KIND, { at: `d.${p("observedAt")}`, tenant: `d.${p("tenant")}`, fallback: `interval '${keep}'` })}
    limit 50000
  );
  get diagnostics v_rows = row_count;
  delete from ${batches} x where x.${b("createdAt")} < now() - interval '${BATCH_KEYS}';
  return v_purged + v_rows;
end;
$$;
${serviceGrant(`${fn("purge_telemetry")}()`)}`;
}
