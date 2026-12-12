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

const account = (code: string): string =>
  `(select id from better_supabase.accounting_accounts where tenant_id = '${TENANT}' and code = '${code}')`;

const SETUP = `
  ${SERVICE}
  perform better_supabase.setup_accounting('${TENANT}', 'EUR', null);
  perform better_supabase.open_fiscal_year('${TENANT}', 2026);
  perform better_supabase.upsert_accounting_account('${TENANT}', '1210', 'Due from affiliates', 'asset');
  perform better_supabase.upsert_accounting_account('${TENANT}', '2210', 'Due to affiliates', 'liability');
  perform better_supabase.upsert_accounting_account('${TENANT}', '4910', 'Intercompany revenue', 'income');
  perform better_supabase.upsert_accounting_account('${TENANT}', '5910', 'Intercompany expense', 'expense');
  perform better_supabase.upsert_accounting_account('${TENANT}', '3910', 'Translation reserve', 'equity');
  perform better_supabase.setup_accounting_consolidation('${TENANT}', 'EUR', ${account("3910")});
  perform better_supabase.upsert_accounting_entity('${TENANT}', 'A', 'Alpha BV', 'EUR');
  perform better_supabase.upsert_accounting_entity('${TENANT}', 'B', 'Beta Ltd', 'GBP');
  perform better_supabase.set_accounting_interentity_accounts('${TENANT}', 'A', null, ${account("1210")}, ${account("2210")});
  perform better_supabase.set_accounting_interentity_accounts('${TENANT}', 'B', null, ${account("1210")}, ${account("2210")});
  perform better_supabase.set_accounting_fx_rate('${TENANT}', 'GBP', 'EUR', '2026-03-15', 1.2);
`;

const journal = `(select id from better_supabase.accounting_journals where tenant_id = '${TENANT}' and code = 'GEN')`;

const CHARGE = `perform better_supabase.post_interentity('${TENANT}', ${journal}, '2026-03-15', 'A', 'B', 10000, 'GBP', ${account("4910")}, ${account("5910")}, 'Management fee');`;

describe("consolidation on Postgres", { timeout: 60_000 }, () => {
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

  it("books both sides of an intercompany charge and links them", async () => {
    await expect(
      run(`do $$
declare
  v_links jsonb;
  v_count integer;
begin
  ${SETUP}
  ${CHARGE}
  v_links := better_supabase.list_accounting_interentity_links('${TENANT}', 'B');
  if jsonb_array_length(v_links) <> 1 or v_links -> 0 ->> 'amount' <> '10000' then raise exception 'links %', v_links; end if;
  select count(*) into v_count from better_supabase.accounting_entries where tenant_id = '${TENANT}' and source_type = 'interentity' and status = 'posted';
  if v_count <> 2 then raise exception 'two entries post: %', v_count; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("consolidates to zero intercompany balances and reports the translation difference", async () => {
    await expect(
      run(`do $$
declare
  v_report jsonb;
begin
  ${SETUP}
  ${CHARGE}
  perform better_supabase.set_accounting_consolidation_rate('${TENANT}', 'GBP', 'EUR', '2026-03-31', 'average', 1.2);
  perform better_supabase.set_accounting_consolidation_rate('${TENANT}', 'GBP', 'EUR', '2026-03-31', 'closing', 1.25);
  perform better_supabase.upsert_accounting_consolidation_group('${TENANT}', 'group', 'Group', '["A","B"]'::jsonb);
  v_report := better_supabase.consolidate_accounting('${TENANT}', 'group', '2026-01-01', '2026-03-31');
  if jsonb_array_length(v_report -> 'consolidated') <> 0 then raise exception 'intercompany accounts remain: %', v_report -> 'consolidated'; end if;
  if jsonb_array_length(v_report -> 'eliminated') <> 4 then raise exception 'four lines are removed: %', v_report -> 'eliminated'; end if;
  if v_report -> 'translationDifference' ->> 'amount' <> '500' then raise exception 'translation difference %', v_report -> 'translationDifference'; end if;
  if v_report ->> 'eliminationResidual' <> '-500' then raise exception 'residual %', v_report ->> 'eliminationResidual'; end if;
  if v_report ->> 'translationAccountAmount' <> '0' then raise exception 'translation account %', v_report ->> 'translationAccountAmount'; end if;
  if v_report -> 'translationDifference' -> 'entities' -> 0 ->> 'entity' <> 'B' then raise exception 'entity %', v_report -> 'translationDifference'; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps ordinary balances and refuses a missing rate", async () => {
    await expect(
      run(`do $$
declare
  v_report jsonb;
  v_failed boolean := false;
begin
  ${SETUP}
  ${CHARGE}
  perform better_supabase.upsert_accounting_entry(${journal}, '2026-03-16',
    '[{"accountCode":"5910","debit":3000,"dimensions":{"entity":"A"}},{"accountCode":"2210","credit":3000,"dimensions":{"entity":"A"}}]'::jsonb);
  perform better_supabase.post_accounting_entry((select id from better_supabase.accounting_entries where tenant_id = '${TENANT}' and source_type is null));
  begin
    perform better_supabase.consolidate_accounting('${TENANT}', null, null, '2026-03-31');
  exception when others then
    v_failed := true;
  end;
  if not v_failed then raise exception 'a missing rate refuses the report'; end if;
  perform better_supabase.set_accounting_consolidation_rate('${TENANT}', 'GBP', 'EUR', '2026-03-31', 'average', 1.2);
  perform better_supabase.set_accounting_consolidation_rate('${TENANT}', 'GBP', 'EUR', '2026-03-31', 'closing', 1.25);
  v_report := better_supabase.consolidate_accounting('${TENANT}', null, null, '2026-03-31');
  if jsonb_array_length(v_report -> 'consolidated') <> 2 then raise exception 'two accounts keep a balance: %', v_report -> 'consolidated'; end if;
  if v_report ->> 'translationAccountAmount' <> '0' then raise exception 'a balanced book needs no translation: %', v_report ->> 'translationAccountAmount'; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("checks the setup and the charge", async () => {
    await expect(
      run(`do $$
declare
  v_failed text;
begin
  ${SETUP}
  begin
    perform better_supabase.post_interentity('${TENANT}', ${journal}, '2026-03-15', 'A', 'A', 100, 'GBP', ${account("4910")}, ${account("5910")});
  exception when others then v_failed := sqlerrm; end;
  if v_failed is null then raise exception 'one entity cannot charge itself'; end if;
  v_failed := null;
  begin
    perform better_supabase.post_interentity('${TENANT}', ${journal}, '2026-03-15', 'A', 'B', 100, 'USD', ${account("4910")}, ${account("5910")});
  exception when others then v_failed := sqlerrm; end;
  if v_failed is null then raise exception 'a GBP entity books in GBP'; end if;
  v_failed := null;
  begin
    perform better_supabase.upsert_accounting_consolidation_group('${TENANT}', 'bad', 'Bad', '["Z"]'::jsonb);
  exception when others then v_failed := sqlerrm; end;
  if v_failed is null then raise exception 'an unknown member is refused'; end if;
  v_failed := null;
  begin
    perform better_supabase.set_accounting_consolidation_rate('${TENANT}', 'GBP', 'GBP', '2026-03-31', 'average', 1);
  exception when others then v_failed := sqlerrm; end;
  if v_failed is null then raise exception 'a rate needs two currencies'; end if;
  if better_supabase.get_accounting_consolidation('${TENANT}') ->> 'presentationCurrency' <> 'EUR' then raise exception 'settings'; end if;
  if jsonb_array_length(better_supabase.list_accounting_entities('${TENANT}')) <> 2 then raise exception 'entities'; end if;
  if jsonb_array_length(better_supabase.list_accounting_interentity_accounts('${TENANT}')) <> 2 then raise exception 'accounts'; end if;
  if jsonb_array_length(better_supabase.list_accounting_consolidation_rates('${TENANT}')) <> 0 then raise exception 'rates'; end if;
  if jsonb_array_length(better_supabase.list_accounting_consolidation_groups('${TENANT}')) <> 0 then raise exception 'groups'; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
