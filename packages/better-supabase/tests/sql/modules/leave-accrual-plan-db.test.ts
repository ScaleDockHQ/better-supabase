import { describe, expect, it } from "vitest";

import { renderBlocks as render } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const USER = "22222222-2222-4222-8222-222222222222";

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

/** Declares `v_type`, `v_n` and a helper that reads the year's balance. */
const HEAD = `do $$
declare
  v_type uuid;
  v_n integer;
  v_balance numeric;
begin
  ${SERVICE}
  v_type := (better_supabase.upsert_leave_type('${TENANT}', 'vacation', 'Vacation') ->> 'id')::uuid;
`;

const balanceOf = (period: number): string =>
  `select (b ->> 'available')::numeric into v_balance
    from jsonb_array_elements(better_supabase.leave_balances('${TENANT}', '${USER}', ${period})) b
    where b ->> 'typeId' = v_type::text;`;

const expectBalance = (period: number, want: number): string =>
  `${balanceOf(period)}
  if v_balance is distinct from ${want} then
    raise exception 'balance of % is %, want ${want}', ${period}, v_balance;
  end if;`;

describe("leave accrual plans on Postgres", { timeout: 120_000 }, () => {
  it("accrues 24 days in year one and 30 in year two, and again writes nothing", async () => {
    await expect(
      run(`${HEAD}
  v_n := better_supabase.accrue_leave_plan('${TENANT}', v_type, ${PLAN},
    '[{"id": "${USER}", "startDate": "2025-01-01"}]', date '2026-12-31');
  if v_n <> 24 then raise exception 'wrote % entries', v_n; end if;
  ${expectBalance(2025, 24)}
  ${expectBalance(2026, 30)}
  -- Idempotent: the same run writes nothing.
  v_n := better_supabase.accrue_leave_plan('${TENANT}', v_type, ${PLAN},
    '[{"id": "${USER}", "startDate": "2025-01-01"}]', date '2026-12-31');
  if v_n <> 0 then raise exception 'second run wrote %', v_n; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("stops accruing at the balance cap", async () => {
    await expect(
      run(`${HEAD}
  -- 10, 10, then 5 of the third, then nothing: the cap is 25.
  v_n := better_supabase.accrue_leave_plan('${TENANT}', v_type,
    '{"levels": [{"startAfterMonths": 0, "amount": 10, "frequency": "monthly", "balanceCap": 25}]}'::jsonb,
    '[{"id": "${USER}", "startDate": "2026-01-01"}]', date '2026-04-01');
  if v_n <> 3 then raise exception 'wrote % entries', v_n; end if;
  ${expectBalance(2026, 25)}
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("expires carried-over days beyond the cap on 1 July", async () => {
    await expect(
      run(`${HEAD}
  v_n := better_supabase.accrue_leave_plan('${TENANT}', v_type, ${PLAN},
    '[{"id": "${USER}", "startDate": "2024-07-01"}]', date '2025-12-31');
  ${expectBalance(2025, 27)}
  perform better_supabase.close_leave_year('${TENANT}', 2025);
  v_n := better_supabase.accrue_leave_plan('${TENANT}', v_type, ${PLAN},
    '[{"id": "${USER}", "startDate": "2024-07-01"}]', date '2026-06-30');
  -- 27 carried over; the cap of 30 leaves room for 3 of the 15 accrued.
  ${expectBalance(2026, 30)}
  v_n := better_supabase.accrue_leave_plan('${TENANT}', v_type, ${PLAN},
    '[{"id": "${USER}", "startDate": "2024-07-01"}]', date '2026-07-01');
  -- The 27 carried days beyond 5 expire: 22 go.
  ${expectBalance(2026, 8)}
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
