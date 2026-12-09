import { describe, expect, it } from "vitest";

import { assertCron, isCron } from "../../../src/core/cron.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const STUB = `
do $$
declare r text;
begin
  foreach r in array array['anon', 'authenticated', 'service_role', 'supabase_auth_admin'] loop
    if not exists (select 1 from pg_roles where rolname = r) then
      execute format('create role %I', r);
    end if;
  end loop;
end;
$$;
create schema if not exists auth;
create or replace function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claims', true)::jsonb ->> 'sub', '')::uuid $$;
create or replace function auth.jwt() returns jsonb language sql stable as
  $$ select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;
create table if not exists auth.users (id uuid primary key);
`;

const VALID = [
  "0 3 * * *",
  "*/5 * * * *",
  "0 9-17/2 * * mon-fri",
  "0 0 1,15 jan,JUL *",
  "59 23 31 12 7",
  "@daily",
  "@Hourly",
  "30 seconds",
  "5 minutes",
  "2 hours",
];

const INVALID = [
  "abc 99 * * *",
  "60 * * * *",
  "0 24 * * *",
  "0 0 0 * *",
  "0 0 * 13 *",
  "0 0 * * 8",
  "5-1 * * * *",
  "*/0 * * * *",
  "1,,2 * * * *",
  "0 0 * * * *",
  "* * * *",
  "every day",
  "0 seconds",
  "",
];

const list = (values: readonly string[]): string =>
  `array[${values.map((value) => `'${value}'`).join(", ")}]::text[]`;

describe("cron schedules", { timeout: 120_000 }, () => {
  it("agrees with assertCron", () => {
    for (const value of VALID) {
      expect(() => {
        assertCron(value);
      }).not.toThrow();
      expect(isCron(value)).toBe(true);
    }

    for (const value of INVALID) {
      expect(isCron(value)).toBe(false);
    }
  });

  it("refuses a schedule outside the cron ranges in the drain scheduler's schedule_job", async () => {
    const files = renderBlocks(["queue"], {
      modules: { queue: { options: { backend: "table", scheduler: "drain" } } },
    });

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [
        STUB,
        ...files
          .filter((file) => file.kind === "schema")
          .map((file) => file.contents),
      ],
      seed: [
        ...files
          .filter((file) => file.kind === "data")
          .map((file) => file.contents),
        `do $$
declare
  v_value text;
  v_hint text;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  foreach v_value in array ${list(VALID)} loop
    if not better_supabase.cron_schedule_valid(v_value) then
      raise exception '% is refused', v_value;
    end if;
  end loop;
  foreach v_value in array ${list(INVALID)} loop
    if better_supabase.cron_schedule_valid(v_value) then
      raise exception '% is accepted', v_value;
    end if;
  end loop;
  begin
    perform better_supabase.schedule_job('nightly', 'abc 99 * * *', 'q');
    raise exception 'schedule_job accepted abc 99 * * *';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'SCHEDULE_INVALID' then
      raise exception 'expected SCHEDULE_INVALID, got % (%)', v_hint, sqlerrm;
    end if;
  end;
  perform better_supabase.schedule_job('nightly', '0 3 * * *', 'q');
end;
$$;`,
      ],
    });

    expect(stack.url).not.toBe("");
  });
});
