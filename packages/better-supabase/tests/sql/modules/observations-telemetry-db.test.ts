import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { LiteLayout } from "../../support/lite-layouts.ts";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const USER = "33333333-3333-4333-8333-333333333333";

const PRELUDE = `
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const modulesOf = (telemetry: unknown) =>
  // SAFETY: the rejection case passes a malformed value on purpose.
  ({ observations: { options: { telemetry } } }) as AnyBlocksConfig;

const files = renderBlocks(["observations", "housekeeping"], {
  modules: modulesOf({ keepFor: "90 days" }),
});

const contents = (kind: string): string[] =>
  files.filter((file) => file.kind === kind).map((file) => file.contents);

const LAYOUT: LiteLayout = {
  migrations: [PRELUDE, ...contents("schema")],
  seed: [
    ...contents("data"),
    `insert into auth.users (id) values ('${USER}') on conflict do nothing;
     insert into better_supabase.memberships (organization_id, user_id, role) values ('${TENANT}', '${USER}', 'member');`,
  ],
};

const db = liteLayouts([LAYOUT]);

const check = (body: string): Promise<void> =>
  db.run(
    LAYOUT,
    `do $$
declare
  v_out jsonb;
  v_again jsonb;
  v_hint text;
  v_count integer;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
${body}
end $$;`,
  );

const point = (metric: string, value: string, ago: string): string =>
  `jsonb_build_object('device', 'pump-1', 'metric', '${metric}', 'value', ${value}, 'at', now() - interval '${ago}')`;

const ingest = (points: readonly string[], key = "null"): string =>
  `better_supabase.ingest_telemetry('${TENANT}', jsonb_build_array(${points.join(", ")}), ${key})`;

const refused = (statement: string, hint: string): string => `
  begin
    perform ${statement};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then raise exception 'expected ${hint}, got %: %', v_hint, sqlerrm; end if;
  end;`;

describe("raw telemetry", { timeout: 120_000 }, () => {
  it("keeps a point once, and answers a batch key with its first result", async () => {
    await check(`
  v_out := ${ingest([point("temp", "1", "2 hours"), point("temp", "2", "1 hour"), point("temp", "2", "1 hour"), point("temp", "9", "-1 day"), point("temp", "9", "200 days")], "'b-1'")};
  if v_out <> '{"inserted": 2, "duplicates": 1, "skipped": 2, "replayed": false}' then raise exception 'first: %', v_out; end if;
  v_again := ${ingest([point("temp", "1", "2 hours"), point("temp", "2", "1 hour"), point("temp", "2", "1 hour"), point("temp", "9", "-1 day"), point("temp", "9", "200 days")], "'b-1'")};
  if v_again <> v_out || '{"replayed": true}' then raise exception 'again: %', v_again; end if;
${refused(ingest([point("temp", "3", "1 minute")], "'b-1'"), "TELEMETRY_BATCH_REUSED")}
  v_out := ${ingest([point("temp", "5", "1 hour"), point("rpm", "7", "3 hours")])};
  if v_out ->> 'inserted' <> '1' or v_out ->> 'duplicates' <> '1' then raise exception 'without a key: %', v_out; end if;
  select count(*) into v_count from better_supabase.telemetry_points;
  if v_count <> 3 then raise exception 'points: %', v_count; end if;`);
  });

  it("keeps the latest value per device and metric, whatever order points arrive in", async () => {
    await check(`
  perform ${ingest([point("temp", "20", "1 hour"), point("temp", "10", "2 hours"), point("rpm", "5", "1 minute")])};
  perform ${ingest([point("temp", "99", "3 hours")])};
  v_out := better_supabase.latest_telemetry('${TENANT}', array['pump-1']);
  if v_out #>> '{1,value}' <> '20' or v_out #>> '{0,value}' <> '5' or jsonb_array_length(v_out) <> 2 then raise exception 'latest: %', v_out; end if;
  v_out := better_supabase.telemetry_series('${TENANT}', 'pump-1', 'temp', now() - interval '1 day');
  if jsonb_path_query_array(v_out, '$[*].value') <> '[99, 10, 20]' then raise exception 'series: %', v_out; end if;
  v_out := better_supabase.telemetry_series('${TENANT}', 'pump-1', 'temp', now() - interval '1 day', "limit" => 1);
  if jsonb_path_query_array(v_out, '$[*].value') <> '[20]' then raise exception 'limit: %', v_out; end if;
  v_out := better_supabase.telemetry_series('${TENANT}', 'pump-1', 'temp', now() - interval '1 year', bucket => 'month');
  select sum((b ->> 'count')::integer) into v_count from jsonb_array_elements(v_out) b;
  if v_count <> 3 then raise exception 'buckets: %', v_out; end if;
${refused(`better_supabase.telemetry_series('${TENANT}', 'pump-1', 'temp', now(), bucket => 'second')`, "TELEMETRY_INVALID")}`);
  });

  it("refuses a malformed batch and a caller that isn't the service role", async () => {
    await check(`
${refused(ingest([point("temp", `'warm'`, "1 hour")]), "TELEMETRY_INVALID")}
${refused(ingest([point("temp", "null", "1 hour")]), "TELEMETRY_INVALID")}
${refused(ingest([point("", "1", "1 hour")]), "TELEMETRY_INVALID")}
${refused(`better_supabase.ingest_telemetry('${TENANT}', '{}')`, "TELEMETRY_INVALID")}
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${USER}"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
${refused(ingest([point("temp", "1", "1 hour")]), "TELEMETRY_FORBIDDEN")}`);
  });

  it("shows members their own organization's points only", async () => {
    await check(`
  perform ${ingest([point("temp", "1", "1 hour")])};
  perform better_supabase.ingest_telemetry('${OTHER}', jsonb_build_array(${point("temp", "2", "1 hour")}));
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${USER}","app_metadata":{"tenant_id":"${TENANT}"}}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '${USER}', true);
  set local role authenticated;
  if better_supabase.latest_telemetry('${TENANT}') #>> '{0,value}' is distinct from '1' then raise exception 'own points are hidden'; end if;
  if better_supabase.latest_telemetry('${OTHER}') <> '[]'
    or better_supabase.telemetry_series('${OTHER}', 'pump-1', 'temp', now() - interval '1 day') <> '[]' then
    raise exception 'another organization is visible';
  end if;`);
  });

  it("drops whole months and old rows past its own retention, and keeps the latest value", async () => {
    await check(`
  if not exists (select 1 from pg_inherits where inhparent = 'better_supabase.telemetry_points'::regclass and inhrelid::regclass::text like '%telemetry_points_p%') then
    raise exception 'no monthly partitions';
  end if;
  perform ${ingest([point("temp", "1", "1 hour")], "'b-1'")};
  execute format('create table better_supabase.telemetry_points_p202401 partition of better_supabase.telemetry_points for values from (%L) to (%L)', '2024-01-01T00:00:00Z', '2024-02-01T00:00:00Z');
  insert into better_supabase.telemetry_points values
    ('${TENANT}', 'pump-1', 'temp', '2024-01-05T00:00:00Z', 1), ('${TENANT}', 'pump-1', 'temp', '2023-01-05T00:00:00Z', 1);
  update better_supabase.telemetry_batches set created_at = now() - interval '8 days';
  v_count := better_supabase.purge_telemetry();
  if v_count <> 2 then raise exception 'purged: %', v_count; end if;
  if to_regclass('better_supabase.telemetry_points_p202401') is not null then raise exception 'the month is still there'; end if;
  if (select count(*) from better_supabase.telemetry_points) <> 1 or exists (select 1 from better_supabase.telemetry_batches)
    or (select count(*) from better_supabase.telemetry_latest) <> 1 then
    raise exception 'wrong rows left';
  end if;`);
  });

  it("is off by default and refuses another retention", () => {
    for (const off of [undefined, false]) {
      expect(
        moduleBody("observations", { modules: modulesOf(off) }),
      ).not.toContain("telemetry_points");
    }

    expect(() =>
      moduleBody("observations", { modules: modulesOf({ keepFor: "long" }) }),
    ).toThrow(/telemetry is true or/u);
  });
});
