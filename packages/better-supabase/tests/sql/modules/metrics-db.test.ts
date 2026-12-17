import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";

const PRELUDE = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create table public.orders (
  id bigint generated always as identity primary key,
  organization_id uuid not null,
  placed_at timestamptz not null
);`;

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;`;

const schemaOf = (): readonly string[] =>
  renderBlocks(["memberships", "permissions", "metrics"], {
    modules: {
      metrics: {
        options: {
          backfillChunk: "10 days",
          metrics: [
            {
              key: "orders",
              table: "public.orders",
              measure: "count",
              timeColumn: "placed_at",
              rollup: ["day", "month"],
            },
          ],
        },
      },
    },
  })
    .filter((file) => file.kind === "schema")
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

// 100 days of one order a day for the tenant, 5 days for the other.
const SEED = `
insert into public.orders (organization_id, placed_at)
select '${TENANT}', now() - make_interval(days => d) from generate_series(1, 100) d;
insert into public.orders (organization_id, placed_at)
select '${OTHER}', now() - make_interval(days => d) from generate_series(1, 5) d;`;

const METRICS: LiteLayout = {
  migrations: [PRELUDE, ...schemaOf(), ALLOW],
  seed: [SEED],
};

const db = liteLayouts([METRICS]);

const check = (body: string): string => `do $$
declare
  v_result jsonb;
  v_status jsonb;
  v_days bigint;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
${body}
end $$;`;

const days = (tenant: string): string =>
  `(select coalesce(sum(p.value), 0) from better_supabase.metric_points p where p.tenant_id = '${tenant}' and p.metric = 'orders' and p.grain = 'day')`;

describe("metrics backfill in Postgres", () => {
  it("backfills the whole history on the first periodic rollup", async () => {
    await db.run(
      METRICS,
      check(`
  v_status := better_supabase.metric_status('orders', '${TENANT}');
  if not (v_status ->> 'pending')::boolean or v_status ->> 'oldestPoint' is not null then
    raise exception 'status before %', v_status;
  end if;
  perform better_supabase.metrics_rollup();
  if ${days(TENANT)} <> 100 or ${days(OTHER)} <> 5 then
    raise exception 'points % %', ${days(TENANT)}, ${days(OTHER)};
  end if;
  v_status := better_supabase.metric_status('orders', '${TENANT}');
  if (v_status ->> 'pending')::boolean then
    raise exception 'status after %', v_status;
  end if;
  if (select coalesce(sum(p.value), 0) from better_supabase.metric_points p where p.tenant_id = '${TENANT}' and p.grain = 'month') <> 100 then
    raise exception 'months';
  end if;`),
    );
  });

  it("stops at max_chunks and carries on from where it stopped", async () => {
    await db.run(
      METRICS,
      check(`
  v_result := better_supabase.metrics_backfill('orders', '${TENANT}', now(), 3);
  if (v_result ->> 'complete')::boolean or (v_result -> 'metrics' -> 0 ->> 'chunks')::int <> 3 then
    raise exception 'first %', v_result;
  end if;
  if ${days(OTHER)} <> 0 then
    raise exception 'touched another tenant';
  end if;
  v_days := ${days(TENANT)};
  if v_days < 29 or v_days > 31 then
    raise exception 'first chunks rolled % days', v_days;
  end if;
  v_status := better_supabase.metric_status('orders', '${TENANT}');
  if not (v_status ->> 'pending')::boolean then
    raise exception 'pending %', v_status;
  end if;
  v_result := better_supabase.metrics_backfill('orders', '${TENANT}', (v_result -> 'metrics' -> 0 ->> 'before')::timestamptz, 1000);
  if not (v_result ->> 'complete')::boolean or ${days(TENANT)} <> 100 then
    raise exception 'second % %', v_result, ${days(TENANT)};
  end if;
  v_result := better_supabase.metrics_backfill('orders', '${TENANT}');
  if (v_result ->> 'rows')::int <> 0 or not (v_result ->> 'complete')::boolean then
    raise exception 'third %', v_result;
  end if;`),
    );
  });

  it("refuses an unknown metric or a chunk count out of range", async () => {
    await db.run(
      METRICS,
      check(`
  begin
    perform better_supabase.metrics_backfill('nope');
    raise exception 'unknown metric';
  exception when others then
    if sqlerrm not like '%no metric has this key%' then raise; end if;
  end;
  begin
    perform better_supabase.metrics_backfill(null, null, null, 0);
    raise exception 'zero chunks';
  exception when others then
    if sqlerrm not like '%max_chunks%' then raise; end if;
  end;`),
    );
  });
});
