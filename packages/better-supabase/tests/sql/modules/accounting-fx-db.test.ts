import { afterAll, beforeAll, describe, it, expect } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks as render } from "../../../src/sql/render.ts";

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

let connection: PgliteConnection | undefined;
let scenario = 0;

/**
 * Runs `check` on the shared database, in an organization of its own, so the
 * file boots PGlite once.
 */
async function run(check: string): Promise<void> {
  scenario += 1;

  const tenant = `11111111-1111-4111-8111-${String(scenario).padStart(12, "0")}`;

  await connection?.driver.exec(check.replaceAll(TENANT, tenant));
}

// Sets v_receivable, v_bank and v_gain (debit less credit, all dates).
const BALANCES = `select coalesce(sum(l.debit - l.credit) filter (where r.role = 'receivable'), 0),
    coalesce(sum(l.debit - l.credit) filter (where r.role = 'bank'), 0),
    coalesce(sum(l.debit - l.credit) filter (where r.role = 'fx_gain'), 0)
  into v_receivable, v_bank, v_gain
  from better_supabase.accounting_entry_lines l
  join better_supabase.accounting_entries e on e.tenant_id = '${TENANT}' and e.id = l.entry_id and e.status in ('posted', 'reversed')
  join better_supabase.accounting_account_roles r on r.account_id = l.account_id;`;

const SETUP = `
  ${SERVICE}
  perform better_supabase.setup_accounting('${TENANT}', 'EUR', null);
  perform better_supabase.open_fiscal_year('${TENANT}', 2026);
`;

describe("exchange differences on Postgres", { timeout: 60_000 }, () => {
  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();

    const files = render(
      [
        "organizations",
        "outbox",
        "audit",
        "subjects",
        "ledger",
        "tax",
        "accounting",
        "invoices",
      ],
      {},
    );

    await migrateLite(connection, [
      ROLES,
      ...files.filter((file) => file.kind === "schema").map((f) => f.contents),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }

    await connection.driver.exec(ALLOW);
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("stores a batch of rates and keeps one set by hand", async () => {
    await expect(
      run(`do $$
declare
  v_count integer;
begin
  ${SETUP}
  perform better_supabase.set_accounting_fx_rate('${TENANT}', 'USD', 'EUR', '2026-03-02', 0.9);
  v_count := better_supabase.set_accounting_fx_rates('${TENANT}',
    '[{"base":"USD","quote":"EUR","onDate":"2026-03-02","rate":"0.95"},{"base":"GBP","quote":"EUR","onDate":"2026-03-02","rate":"1.17"}]'::jsonb);
  if v_count <> 1 then raise exception 'new rates %', v_count; end if;
  if better_supabase.accounting_fx_rate('${TENANT}', 'USD', 'EUR', '2026-03-02') <> 0.9 then
    raise exception 'the feed replaced a manual rate';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("posts the difference between the issue rate and the payment rate to the exchange gain account", async () => {
    await expect(
      run(`do $$
declare
  v_invoice uuid;
  v_gain bigint;
  v_receivable bigint;
  v_bank bigint;
begin
  ${SETUP}
  perform better_supabase.set_accounting_fx_rate('${TENANT}', 'USD', 'EUR', '2026-03-02', 0.92);
  perform better_supabase.set_accounting_fx_rate('${TENANT}', 'USD', 'EUR', '2026-03-10', 0.95);
  v_invoice := (better_supabase.create_invoice('${TENANT}', '{"title":"Work","currency":"USD"}'::jsonb,
    '[{"description":"Work","unitAmount":"10000","currency":"USD"}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.issue_invoice(v_invoice, '2026-03-02');
  perform better_supabase.record_invoice_payment(v_invoice, 10000, 'USD', '2026-03-10T12:00:00Z', 'bank', 'pay-1');
  ${BALANCES}
  if v_receivable <> 0 then raise exception 'receivable % (want 0)', v_receivable; end if;
  if v_bank <> 9500 then raise exception 'bank % (want 9500)', v_bank; end if;
  if v_gain <> -300 then raise exception 'fx gain % (want a 300 credit)', v_gain; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("posts a loss when the payment rate is lower", async () => {
    await expect(
      run(`do $$
declare
  v_invoice uuid;
  v_gain bigint;
  v_receivable bigint;
  v_bank bigint;
  v_loss bigint;
begin
  ${SETUP}
  perform better_supabase.set_accounting_fx_rate('${TENANT}', 'USD', 'EUR', '2026-03-02', 0.92);
  perform better_supabase.set_accounting_fx_rate('${TENANT}', 'USD', 'EUR', '2026-03-10', 0.9);
  v_invoice := (better_supabase.create_invoice('${TENANT}', '{"title":"Work","currency":"USD"}'::jsonb,
    '[{"description":"Work","unitAmount":"10000","currency":"USD"}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.issue_invoice(v_invoice, '2026-03-02');
  -- Half now, so the snapshot applies to the part that settles.
  perform better_supabase.record_invoice_payment(v_invoice, 5000, 'USD', '2026-03-10T12:00:00Z', 'bank', 'pay-1');
  ${BALANCES}
  if v_receivable <> 4600 then raise exception 'receivable % (want 4600)', v_receivable; end if;
  if v_bank <> 4500 then raise exception 'bank % (want 4500)', v_bank; end if;
  select coalesce(sum(l.debit - l.credit), 0) into v_loss from better_supabase.accounting_entry_lines l
    join better_supabase.accounting_entries e on e.tenant_id = '${TENANT}' and e.id = l.entry_id
    join better_supabase.accounting_account_roles r on r.account_id = l.account_id and r.role = 'fx_loss';
  if v_loss <> 100 then raise exception 'fx loss % (want a 100 debit)', v_loss; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("revalues an open foreign receivable and reverses it on the first day of the next period", async () => {
    await expect(
      run(`do $$
declare
  v_invoice uuid;
  v_result jsonb;
  v_again jsonb;
  v_gain bigint;
  v_receivable bigint;
  v_bank bigint;
  v_reversal record;
begin
  ${SETUP}
  perform better_supabase.set_accounting_fx_rate('${TENANT}', 'USD', 'EUR', '2026-03-02', 0.92);
  perform better_supabase.set_accounting_fx_rate('${TENANT}', 'USD', 'EUR', '2026-03-31', 0.97);
  v_invoice := (better_supabase.create_invoice('${TENANT}', '{"title":"Work","currency":"USD"}'::jsonb,
    '[{"description":"Work","unitAmount":"10000","currency":"USD"}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.issue_invoice(v_invoice, '2026-03-02');
  v_result := better_supabase.revalue_accounting_currencies('${TENANT}', '2026-03-31');
  if v_result ->> 'entryId' is null or v_result ->> 'reversalId' is null or (v_result ->> 'created')::boolean is not true then
    raise exception 'no revaluation: %', v_result;
  end if;
  if v_result ->> 'reverseOn' <> '2026-04-01' then raise exception 'reverse on %', v_result ->> 'reverseOn'; end if;
  if jsonb_array_length(v_result -> 'adjustments') <> 1 or v_result -> 'adjustments' -> 0 ->> 'adjustment' <> '500' then
    raise exception 'adjustments %', v_result -> 'adjustments';
  end if;
  select e.entry_date, e.status, e.reverses_id into v_reversal from better_supabase.accounting_entries e where e.id = (v_result ->> 'reversalId')::uuid;
  if v_reversal.entry_date <> '2026-04-01' or v_reversal.status <> 'posted' or v_reversal.reverses_id <> (v_result ->> 'entryId')::uuid then
    raise exception 'reversal %', v_reversal;
  end if;
  -- At the period end the receivable stands at the closing rate; after the
  -- reversal it is back at the rate it was booked at.
  select coalesce(sum(l.debit - l.credit), 0) into v_receivable from better_supabase.accounting_entry_lines l
    join better_supabase.accounting_entries e on e.tenant_id = '${TENANT}' and e.id = l.entry_id and e.status in ('posted', 'reversed') and e.entry_date <= '2026-03-31'
    join better_supabase.accounting_account_roles r on r.account_id = l.account_id and r.role = 'receivable';
  if v_receivable <> 9700 then raise exception 'receivable at period end % (want 9700)', v_receivable; end if;
  select coalesce(sum(l.debit - l.credit), 0) into v_receivable from better_supabase.accounting_entry_lines l
    join better_supabase.accounting_entries e on e.tenant_id = '${TENANT}' and e.id = l.entry_id and e.status in ('posted', 'reversed')
    join better_supabase.accounting_account_roles r on r.account_id = l.account_id and r.role = 'receivable';
  if v_receivable <> 9200 then raise exception 'receivable after reversal % (want 9200)', v_receivable; end if;
  select coalesce(sum(l.debit - l.credit), 0) into v_gain from better_supabase.accounting_entry_lines l
    join better_supabase.accounting_entries e on e.tenant_id = '${TENANT}' and e.id = l.entry_id and e.status in ('posted', 'reversed') and e.entry_date <= '2026-03-31'
    join better_supabase.accounting_account_roles r on r.account_id = l.account_id and r.role = 'fx_gain';
  if v_gain <> -500 then raise exception 'unrealized gain % (want a 500 credit)', v_gain; end if;
  v_again := better_supabase.revalue_accounting_currencies('${TENANT}', '2026-03-31');
  if v_again ->> 'entryId' <> v_result ->> 'entryId' or (v_again ->> 'created')::boolean then
    raise exception 'a second run posted again: %', v_again;
  end if;
  -- Paying at the closing rate in April settles at the booked rate with no
  -- adjustment left over from the revaluation.
  perform better_supabase.set_accounting_fx_rate('${TENANT}', 'USD', 'EUR', '2026-04-05', 0.97);
  perform better_supabase.record_invoice_payment(v_invoice, 10000, 'USD', '2026-04-05T12:00:00Z', 'bank', 'pay-1');
  ${BALANCES}
  if v_receivable <> 0 then raise exception 'receivable % (want 0)', v_receivable; end if;
  if v_gain <> -500 then raise exception 'realized gain % (want a 500 credit)', v_gain; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("books nothing when no foreign balance moved", async () => {
    await expect(
      run(`do $$
declare
  v_result jsonb;
begin
  ${SETUP}
  v_result := better_supabase.revalue_accounting_currencies('${TENANT}', '2026-03-31');
  if v_result ->> 'entryId' is not null then raise exception 'posted %', v_result; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
