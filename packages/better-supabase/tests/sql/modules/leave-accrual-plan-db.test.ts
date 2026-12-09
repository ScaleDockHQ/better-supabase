import { describe, expect, it } from "vitest";

import { renderBlocks as render } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

// Everyone may do everything: these tests are about the functions' SQL.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

/** The plan of the acceptance: 2 a month for a year, then 2.5, capped at 30. */
const PLAN = `'{"levels": [
    {"startAfterMonths": 0, "amount": 2, "frequency": "monthly"},
    {"startAfterMonths": 12, "amount": 2.5, "frequency": "monthly", "balanceCap": 30, "carryoverCap": 5}
  ], "carryoverExpires": "07-01"}'::jsonb`;

async function run(check: string): Promise<void> {
  const files = render(["leave", "memberships", "ledger"], {});

  const of = (kind: string) =>
    files.filter((file) => file.kind === kind).map((file) => file.contents);

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [ROLES, ...of("schema")],
    seed: [...of("data"), ALLOW, check],
  });

  expect(stack.url).not.toBe("");
}

/** Each scenario has its own leave type and member, so one boot runs them all. */
const scenario = (
  key: string,
  user: string,
  body: (balance: (period: number, want: number) => string) => string,
): string => `do $$
declare
  v_type uuid;
  v_n integer;
  v_balance numeric;
begin
  ${SERVICE}
  v_type := (better_supabase.upsert_leave_type('${TENANT}', '${key}', '${key}') ->> 'id')::uuid;
${body(
  (period, want) => `  select (b ->> 'available')::numeric into v_balance
    from jsonb_array_elements(better_supabase.leave_balances('${TENANT}', '${user}', ${period})) b
    where b ->> 'typeId' = v_type::text;
  if v_balance is distinct from ${want} then
    raise exception '${key}: balance of % is %, want ${want}', ${period}, v_balance;
  end if;`,
)}
end;
$$;`;

const accrue = (
  user: string,
  plan: string,
  start: string,
  asOf: string,
): string => `better_supabase.accrue_leave_plan('${TENANT}', v_type, ${plan},
    '[{"id": "${user}", "startDate": "${start}"}]', date '${asOf}')`;

const YEAR_ONE = "22222222-2222-4222-8222-222222222221";
const CAPPED = "22222222-2222-4222-8222-222222222222";
const CARRIED = "22222222-2222-4222-8222-222222222223";

describe("leave accrual plans on Postgres", { timeout: 120_000 }, () => {
  it("accrues by levels, stops at the cap and expires carried days on 1 July", async () => {
    await expect(
      run(
        [
          // 24 days in year one, 30 in year two, and a second run writes nothing.
          scenario(
            "levels",
            YEAR_ONE,
            (balance) => `
  v_n := ${accrue(YEAR_ONE, PLAN, "2025-01-01", "2026-12-31")};
  if v_n <> 24 then raise exception 'levels: wrote % entries', v_n; end if;
${balance(2025, 24)}
${balance(2026, 30)}
  v_n := ${accrue(YEAR_ONE, PLAN, "2025-01-01", "2026-12-31")};
  if v_n <> 0 then raise exception 'levels: second run wrote %', v_n; end if;`,
          ),
          // 10, 10, then 5 of the third, then nothing: the cap is 25.
          scenario(
            "capped",
            CAPPED,
            (balance) => `
  v_n := ${accrue(
    CAPPED,
    `'{"levels": [{"startAfterMonths": 0, "amount": 10, "frequency": "monthly", "balanceCap": 25}]}'::jsonb`,
    "2026-01-01",
    "2026-04-01",
  )};
  if v_n <> 3 then raise exception 'capped: wrote % entries', v_n; end if;
${balance(2026, 25)}`,
          ),
          // 27 carried over; the cap of 30 leaves room for 3 of the 15 accrued,
          // and on 1 July the 27 carried days beyond 5 expire: 22 go.
          scenario(
            "carried",
            CARRIED,
            (balance) => `
  v_n := ${accrue(CARRIED, PLAN, "2024-07-01", "2025-12-31")};
${balance(2025, 27)}
  perform better_supabase.close_leave_year('${TENANT}', 2025);
  v_n := ${accrue(CARRIED, PLAN, "2024-07-01", "2026-06-30")};
${balance(2026, 30)}
  v_n := ${accrue(CARRIED, PLAN, "2024-07-01", "2026-07-01")};
${balance(2026, 8)}`,
          ),
        ].join("\n"),
      ),
    ).resolves.toBeUndefined();
  });
});
