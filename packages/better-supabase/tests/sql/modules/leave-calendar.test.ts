import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const CAROL = "66666666-6666-4666-8666-666666666666";
const DAVE = "77777777-7777-4777-8777-777777777777";
const ERIN = "88888888-8888-4888-8888-888888888888";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select auth.uid() = '${CAROL}'::uuid
    or permission = 'leave.request'
    or (permission = 'team.calendar' and auth.uid() = '${DAVE}'::uuid)
$$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select member = '${CAROL}'::uuid or permission = 'leave.request'
$$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}'), ('${CAROL}'), ('${DAVE}'), ('${ERIN}') on conflict do nothing;
insert into better_supabase.memberships (organization_id, user_id, role)
  select '${TENANT}', u, 'member' from unnest(array['${ALICE}', '${CAROL}', '${DAVE}', '${ERIN}']::uuid[]) u
  on conflict do nothing;
`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

const BOOT = { timeout: 180_000 };

async function run(blocks: AnyBlocksConfig, check: string): Promise<void> {
  const files = renderBlocks(["leave"], { modules: blocks });

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      ALLOW,
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

const refused = (call: string, who: string): string => `
  begin
    perform ${call};
    raise exception '% was not refused: ${who}', 'ok';
  exception when insufficient_privilege then null;
  end;`;

const SETUP = `
  ${as(CAROL)}
  v_holiday := (better_supabase.upsert_leave_type('${TENANT}', 'holiday', 'Holiday', 'days', true, false) ->> 'id')::uuid;
  v_sick := (better_supabase.upsert_leave_type('${TENANT}', 'sick', 'Sick', 'days', true, false) ->> 'id')::uuid;
  ${as(ALICE)}
  v_id := (better_supabase.request_leave('${TENANT}', v_holiday, '2099-03-02', '2099-03-03', note => 'dentist') ->> 'id')::uuid;
  v_sick_id := (better_supabase.request_leave('${TENANT}', v_sick, '2099-03-10', '2099-03-10') ->> 'id')::uuid;
  perform better_supabase.request_leave('${TENANT}', v_holiday, '2099-04-01', '2099-04-02');
  ${as(CAROL)}
  perform better_supabase.approve_leave_request(v_id);
  perform better_supabase.approve_leave_request(v_sick_id);`;

const CALENDAR = `do $$
declare
  v_holiday uuid;
  v_sick uuid;
  v_id uuid;
  v_sick_id uuid;
  v_rows jsonb;
begin
  ${SETUP}
  ${as(DAVE)}
  v_rows := better_supabase.leave_calendar('${TENANT}', '2099-03-01', '2099-04-30');
  if jsonb_array_length(v_rows) <> 2 then
    raise exception 'the calendar should list the two approved absences, got %', v_rows;
  end if;
  if v_rows -> 0 ->> 'id' <> v_id::text or v_rows -> 0 ->> 'type' <> 'Holiday'
    or v_rows -> 0 ->> 'userId' <> '${ALICE}' or v_rows -> 0 ->> 'startsOn' <> '2099-03-02' or v_rows -> 0 ->> 'endsOn' <> '2099-03-03' then
    raise exception 'the calendar lost who or when: %', v_rows -> 0;
  end if;
  if v_rows -> 1 ->> 'id' <> v_sick_id::text or v_rows -> 1 ? 'type' and v_rows -> 1 ->> 'type' is not null
    or v_rows -> 1 ->> 'typeId' is not null then
    raise exception 'the calendar showed a hidden type: %', v_rows -> 1;
  end if;
  if exists (select 1 from jsonb_array_elements(v_rows) e where e ? 'note' or e ? 'amount' or e ? 'decisionNote' or e ? 'status') then
    raise exception 'the calendar showed details: %', v_rows;
  end if;
  ${refused(`better_supabase.list_leave_requests('${TENANT}', everyone => true)`, "list")}
  begin
    perform better_supabase.get_leave_request(v_id);
    raise exception 'the calendar key read a request by id';
  exception when no_data_found then null;
  end;
  ${refused(`better_supabase.leave_balances('${TENANT}', '${ALICE}', 2099)`, "balances")}
  ${refused(`better_supabase.leave_ledger_entries('${TENANT}', '${ALICE}', 2099)`, "ledger")}
  begin
    perform better_supabase.leave_calendar('${TENANT}', '2099-01-01', '2100-03-01');
    raise exception 'a range over 400 days was accepted';
  exception when invalid_parameter_value then null;
  end;

  ${as(ERIN)}
  ${refused(`better_supabase.leave_calendar('${TENANT}', '2099-03-01', '2099-04-30')`, "a member without a key")}

  ${as(CAROL)}
  v_rows := better_supabase.leave_calendar('${TENANT}', '2099-03-01', '2099-04-30');
  if jsonb_array_length(v_rows) <> 2 or better_supabase.get_leave_request(v_id) ->> 'note' <> 'dentist' then
    raise exception 'a reader lost the calendar or the details';
  end if;
end;
$$;`;

const READ_ONLY = `do $$
declare
  v_holiday uuid;
  v_sick uuid;
  v_id uuid;
  v_sick_id uuid;
begin
  ${SETUP}
  ${as(DAVE)}
  ${refused(`better_supabase.leave_calendar('${TENANT}', '2099-03-01', '2099-04-30')`, "a key the block does not name")}
  ${as(CAROL)}
  if jsonb_array_length(better_supabase.leave_calendar('${TENANT}', '2099-03-01', '2099-04-30')) <> 2 then
    raise exception 'a reader lost the calendar without the calendar key';
  end if;
end;
$$;`;

describe("leave calendar", BOOT, () => {
  it("shows who is away and when to the calendar key, without details", async () => {
    await expect(
      run(
        {
          leave: {
            options: { approvals: false, feed: { hideTypes: ["sick"] } },
            permissions: { calendar: "team.calendar" },
          },
        },
        CALENDAR,
      ),
    ).resolves.toBeUndefined();
  });

  it("opens the calendar only to readers without permissions.calendar", async () => {
    await expect(
      run({ leave: { options: { approvals: false } } }, READ_ONLY),
    ).resolves.toBeUndefined();
  });
});
