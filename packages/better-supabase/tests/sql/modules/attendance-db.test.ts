import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";

const SETUP = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}') on conflict do nothing;
insert into better_supabase.memberships (organization_id, user_id, role)
  values ('${TENANT}', '${ALICE}', 'member') on conflict do nothing;
`;

const files = renderBlocks(["public-holidays", "attendance", "sick-leave"], {});

const check = (body: string): string => `do $$
declare
  v_cal jsonb;
  v_rec jsonb;
  v_case jsonb;
  v_rows jsonb;
  v_hint text;
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
${body}
end $$;`;

async function run(body: string): Promise<void> {
  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      SETUP,
      ...files.filter((f) => f.kind === "schema").map((f) => f.contents),
    ],
    seed: [
      ...files.filter((f) => f.kind === "data").map((f) => f.contents),
      ALLOW,
      check(body),
    ],
  });

  expect(stack.url).not.toBe("");
}

describe("attendance, sick leave and public holidays on Postgres", () => {
  it("declares the tables and permissions", () => {
    const sql = files.map((file) => file.contents).join("\n");

    expect(sql).toContain("holiday_calendars");
    expect(sql).toContain("attendance_records");
    expect(sql).toContain("sick_leave_cases");
    expect(sql).toContain("sick_leave.report");
  });

  it(
    "seeds a national calendar, adds a region and edits a day",
    { timeout: 120_000 },
    async () => {
      await run(`
  v_cal := better_supabase.save_holiday_calendar('${TENANT}', 'DE', null, 'Germany');
  v_cal := better_supabase.seed_public_holidays('${TENANT}', 'DE', null);
  perform better_supabase.seed_public_holidays('${TENANT}', 'DE', 'BY');
  if better_supabase.public_holiday_name('${TENANT}', '2026-12-25', 'DE', null) is null then raise exception 'christmas'; end if;
  if better_supabase.public_holiday_name('${TENANT}', '2026-12-28', 'DE', null) is not null then raise exception 'a Monday after'; end if;
  if better_supabase.public_holiday_name('${TENANT}', '2026-01-06', 'DE', 'BY') is null then raise exception 'epiphany in Bavaria'; end if;
  if better_supabase.public_holiday_name('${TENANT}', '2026-01-06', 'DE', null) is not null then raise exception 'epiphany is regional'; end if;
  if (better_supabase.public_holiday_on('${TENANT}', '2026-12-25', 'DE', null) ->> 'isHoliday')::boolean is not true then raise exception 'on'; end if;
  perform better_supabase.upsert_public_holiday((v_cal ->> 'id')::uuid, '2026-06-01', 'Company day');
  if better_supabase.public_holiday_name('${TENANT}', '2026-06-01', 'DE', null) <> 'Company day' then raise exception 'custom day'; end if;
  perform better_supabase.delete_public_holiday((v_cal ->> 'id')::uuid, '2026-06-01');
  if jsonb_array_length(better_supabase.list_public_holidays('${TENANT}', '2026-12-01', '2026-12-31', 'DE', null)) < 2 then raise exception 'december list'; end if;`);
    },
  );

  it(
    "clocks in and out, corrects and summarizes with holidays",
    { timeout: 120_000 },
    async () => {
      await run(`
  perform better_supabase.seed_public_holidays('${TENANT}', 'DE', null);
  v_rec := better_supabase.clock_in('${TENANT}', null, '2026-12-25 08:00+00', 'web', null, null);
  begin
    perform better_supabase.clock_in('${TENANT}', null, '2026-12-25 08:30+00', 'web', null, null);
    raise exception 'expected ATTENDANCE_OPEN';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'ATTENDANCE_ALREADY_CLOCKED_IN' then raise exception 'got %: %', v_hint, sqlerrm; end if;
  end;
  v_rec := better_supabase.clock_out('${TENANT}', null, '2026-12-25 17:00+00', 1800);
  v_rec := better_supabase.correct_attendance((v_rec ->> 'id')::uuid, '2026-12-25 08:00+00', '2026-12-25 16:00+00', 1800, 'forgot to stop');
  v_rows := better_supabase.attendance_summary('${TENANT}', '2026-12-01', '2026-12-31', null, 'UTC', 'DE', null);
  if (v_rows -> 0 ->> 'workedSeconds')::integer <> 27000 then raise exception 'worked: %', v_rows; end if;
  if v_rows -> 0 ->> 'holiday' is null then raise exception 'holiday: %', v_rows; end if;
  if jsonb_array_length(better_supabase.list_attendance('${TENANT}', '2026-12-01', '2026-12-31', null, 'UTC')) <> 1 then raise exception 'list'; end if;`);
    },
  );

  it(
    "reports sick, updates, recovers and counts days",
    { timeout: 120_000 },
    async () => {
      await run(`
  perform better_supabase.seed_public_holidays('${TENANT}', 'DE', null);
  v_case := better_supabase.report_sick('${TENANT}', null, '2026-12-23', '2026-12-30', 100, null);
  v_case := better_supabase.update_sick_leave((v_case ->> 'id')::uuid, 50, '2027-01-04', 'half days', '2026-12-28');
  if jsonb_array_length(v_case -> 'updates') < 2 then raise exception 'updates: %', v_case; end if;
  v_case := better_supabase.recover_sick_leave((v_case ->> 'id')::uuid, '2026-12-31');
  if v_case ->> 'status' = 'open' then raise exception 'recovered: %', v_case; end if;
  if better_supabase.sick_leave_days((v_case ->> 'id')::uuid, 'DE', null) ->> 'workingDays' <> '5' then raise exception 'days: %', better_supabase.sick_leave_days((v_case ->> 'id')::uuid, 'DE', null); end if;
  if jsonb_array_length(better_supabase.list_sick_leave('${TENANT}', null, null)) <> 1 then raise exception 'list'; end if;
  if better_supabase.get_sick_leave_case((v_case ->> 'id')::uuid) ->> 'id' is null then raise exception 'get'; end if;`);
    },
  );
});
