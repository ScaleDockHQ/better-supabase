import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks as render } from "../../../src/sql/render.ts";

const TENANT = "33333333-3333-4333-8333-333333333333";
const PARTY = "44444444-4444-4444-8444-444444444444";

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
returns boolean language sql stable as $$ select true $$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

/** A dimension with values, the books and an expense journal entry helper. */
const SETUP = `
  ${SERVICE}
  perform better_supabase.setup_accounting('${TENANT}', 'EUR');
  perform better_supabase.open_fiscal_year('${TENANT}', 2026);
  v_gen := (select id from better_supabase.accounting_journals where tenant_id = '${TENANT}' and code = 'GEN');
  perform better_supabase.upsert_accounting_dimension('${TENANT}', 'location', 'Location');
  perform better_supabase.upsert_accounting_dimension('${TENANT}', 'unit', 'Unit');
  perform better_supabase.upsert_accounting_dimension('${TENANT}', 'project', 'Project');
  perform better_supabase.upsert_accounting_dimension('${TENANT}', 'region', 'Region');
  v_location := (select id from better_supabase.accounting_dimensions where tenant_id = '${TENANT}' and key = 'location');
  v_unit := (select id from better_supabase.accounting_dimensions where tenant_id = '${TENANT}' and key = 'unit');
  perform better_supabase.upsert_accounting_dimension_value(v_location, 'NL', 'Netherlands');
  perform better_supabase.upsert_accounting_dimension_value(v_location, 'AMS', 'Amsterdam');
  perform better_supabase.upsert_accounting_dimension_value(v_location, 'RTM', 'Rotterdam');
  perform better_supabase.upsert_accounting_dimension_value(v_unit, 'U1', 'Unit 1');
  perform better_supabase.upsert_accounting_dimension_value(v_unit, 'U2', 'Unit 2');
  perform better_supabase.upsert_accounting_dimension_value(v_unit, 'U3', 'Unit 3');
  perform better_supabase.upsert_accounting_dimension_value((select id from better_supabase.accounting_dimensions where tenant_id = '${TENANT}' and key = 'project'), 'P1', 'Project 1');
  perform better_supabase.upsert_accounting_dimension_value((select id from better_supabase.accounting_dimensions where tenant_id = '${TENANT}' and key = 'region'), 'EU', 'Europe');
  v_nl := (select id from better_supabase.accounting_dimension_values where dimension_id = v_location and code = 'NL');
  v_ams := (select id from better_supabase.accounting_dimension_values where dimension_id = v_location and code = 'AMS');
  v_rtm := (select id from better_supabase.accounting_dimension_values where dimension_id = v_location and code = 'RTM');
`;

const DECLARE = `
  v_gen uuid; v_location uuid; v_unit uuid; v_nl uuid; v_ams uuid; v_rtm uuid;
  v_state text; v_hint text; v_entry uuid; v_result jsonb;
`;

/** Runs `call` and fails unless it raises SQLSTATE `state` with the hint. */
const refuses = (call: string, state: string, hint: string): string => `
  begin
    ${call};
    raise exception 'expected % to refuse', '${hint}';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint;
    if v_state <> '${state}' or v_hint is distinct from '${hint}' then
      raise exception 'refused with % % (want ${state} ${hint})', v_state, v_hint;
    end if;
  end;`;

const entry = (
  date: string,
  account: string,
  amount: number,
  extra = "",
): string =>
  `(better_supabase.upsert_accounting_entry(v_gen, '${date}',
    '[{"accountCode":"${account}","debit":"${amount}"${extra}},{"accountCode":"1000","credit":"${amount}"}]'::jsonb) ->> 'id')::uuid`;

let connection: PgliteConnection | undefined;
let scenario = 0;

async function run(body: string): Promise<void> {
  scenario += 1;

  const tenant = `33333333-3333-4333-8333-${String(scenario).padStart(12, "0")}`;

  await connection?.driver.exec(
    `do $$
declare${DECLARE}
begin
  ${SETUP}
  ${body}
end;
$$;`.replaceAll(TENANT, tenant),
  );
}

describe("accounting dimension rules on Postgres", { timeout: 60_000 }, () => {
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

  it("rolls a parent value up to its children and refuses a cycle", async () => {
    await expect(
      run(`
  perform better_supabase.set_accounting_dimension_value_parent(v_ams, v_nl);
  perform better_supabase.set_accounting_dimension_value_parent(v_rtm, v_nl);
  ${refuses("perform better_supabase.set_accounting_dimension_value_parent(v_nl, v_ams)", "22023", "ACCOUNTING_DIMENSION_INVALID")}
  perform better_supabase.post_accounting_entry(${entry("2026-03-05", "6000", 10_000, ', "dimensions":{"location":"AMS"}')});
  perform better_supabase.post_accounting_entry(${entry("2026-03-06", "6000", 20_000, ', "dimensions":{"location":"RTM"}')});
  if better_supabase.accounting_profit_and_loss('${TENANT}', null, null, '{"location":{"rollup":"NL"}}') ->> 'totalExpenses' <> '30000' then
    raise exception 'rollup %', better_supabase.accounting_profit_and_loss('${TENANT}', null, null, '{"location":{"rollup":"NL"}}');
  end if;
  if better_supabase.accounting_profit_and_loss('${TENANT}', null, null, '{"location":"NL"}') ->> 'totalExpenses' <> '0' then
    raise exception 'exact filter on the parent matched children';
  end if;
  if better_supabase.accounting_trial_balance('${TENANT}', null, null, '{"location":{"rollup":"NL"}}') -> 'totals' ->> 'debit' <> '30000' then
    raise exception 'trial balance rollup';
  end if;
  if better_supabase.accounting_profit_and_loss('${TENANT}', null, null, '{"location":"AMS"}') ->> 'totalExpenses' <> '10000' then
    raise exception 'exact child';
  end if;`),
    ).resolves.toBeUndefined();
  });

  it("requires a dimension, blocks a pair and fills defaults when an entry posts", async () => {
    await expect(
      run(`
  perform better_supabase.upsert_accounting_dimension_rule('${TENANT}', 'account_type', 'expense', 'location', 'code_mandatory');
  perform better_supabase.upsert_accounting_dimension_block('${TENANT}', 'location', 'AMS', 'project', 'P1');
  v_entry := ${entry("2026-03-07", "6000", 5000)};
  ${refuses("perform better_supabase.post_accounting_entry(v_entry)", "22023", "ACCOUNTING_DIMENSION_REQUIRED")}
  v_entry := ${entry("2026-03-07", "6000", 5000, ', "dimensions":{"location":"AMS","project":"P1"}')};
  ${refuses("perform better_supabase.post_accounting_entry(v_entry)", "22023", "ACCOUNTING_DIMENSION_BLOCKED")}
  perform better_supabase.upsert_accounting_dimension_default('${TENANT}', 'party', '${PARTY}', 'location', 'AMS');
  perform better_supabase.upsert_accounting_dimension_default('${TENANT}', 'dimension_value', v_ams::text, 'region', 'EU');
  v_entry := ${entry("2026-03-08", "6000", 7000, `, "partyId":"${PARTY}"`)};
  perform better_supabase.post_accounting_entry(v_entry);
  if (select dimensions from better_supabase.accounting_entry_lines where entry_id = v_entry and debit > 0) <> '{"location":"AMS","region":"EU"}'::jsonb then
    raise exception 'defaults %', (select dimensions from better_supabase.accounting_entry_lines where entry_id = v_entry and debit > 0);
  end if;
  perform better_supabase.upsert_accounting_dimension_rule('${TENANT}', 'account_type', 'expense', 'location', null);
  perform better_supabase.upsert_accounting_dimension_rule('${TENANT}', 'account_type', 'expense', 'location', 'no_code');
  v_entry := ${entry("2026-03-09", "6000", 100, ', "dimensions":{"location":"RTM"}')};
  ${refuses("perform better_supabase.post_accounting_entry(v_entry)", "22023", "ACCOUNTING_DIMENSION_NOT_ALLOWED")}`),
    ).resolves.toBeUndefined();
  });

  it("allocates a rent once per period over three units", async () => {
    await expect(
      run(`
  perform better_supabase.post_accounting_entry(${entry("2026-03-10", "6800", 300_000)});
  v_result := better_supabase.upsert_accounting_allocation_rule('${TENANT}', 'Rent by square meters',
    (select id from better_supabase.accounting_accounts where tenant_id = '${TENANT}' and code = '6800'), 'unit',
    '[{"code":"U1","weight":50},{"code":"U2","weight":30},{"code":"U3","weight":20}]'::jsonb);
  v_result := better_supabase.run_accounting_allocation((v_result ->> 'id')::uuid,
    (select id from better_supabase.accounting_periods where tenant_id = '${TENANT}' and fiscal_year = 2026 and number = 3));
  if v_result ->> 'amount' <> '300000' or (select count(*) from better_supabase.accounting_entry_lines where entry_id = (v_result ->> 'entryId')::uuid) <> 4 then
    raise exception 'run %', v_result;
  end if;
  if (select sum(debit) from better_supabase.accounting_entry_lines where entry_id = (v_result ->> 'entryId')::uuid)
    <> (select sum(credit) from better_supabase.accounting_entry_lines where entry_id = (v_result ->> 'entryId')::uuid) then
    raise exception 'unbalanced';
  end if;
  if better_supabase.accounting_profit_and_loss('${TENANT}', null, null, '{"unit":"U1"}') ->> 'totalExpenses' <> '150000'
    or better_supabase.accounting_profit_and_loss('${TENANT}', null, null, '{"unit":"U3"}') ->> 'totalExpenses' <> '60000' then
    raise exception 'split';
  end if;
  if (better_supabase.run_accounting_allocation((v_result ->> 'ruleId')::uuid, (v_result ->> 'periodId')::uuid) ->> 'alreadyRun')::boolean is not true
    or (select count(*) from better_supabase.accounting_entries where tenant_id = '${TENANT}' and source_type = 'allocation') <> 1 then
    raise exception 'second run booked again';
  end if;`),
    ).resolves.toBeUndefined();
  });
});
