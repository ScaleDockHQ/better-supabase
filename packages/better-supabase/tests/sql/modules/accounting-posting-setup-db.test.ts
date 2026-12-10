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

const SETUP = `
  ${SERVICE}
  perform better_supabase.setup_accounting('${TENANT}', 'EUR', null);
  perform better_supabase.open_fiscal_year('${TENANT}', 2026);
`;

const account = (code: string): string =>
  `(select id from better_supabase.accounting_accounts where tenant_id = '${TENANT}' and code = '${code}')`;

const issue = `(better_supabase.create_invoice('${TENANT}', '{"title":"Work","currency":"EUR"}'::jsonb,
    '[{"description":"Work","unitAmount":"10000"}]'::jsonb) ->> 'id')::uuid`;

// The credit on an account over every posted entry.
const credited = (code: string): string =>
  `(select coalesce(sum(l.credit - l.debit), 0) from better_supabase.accounting_entry_lines l
    join better_supabase.accounting_entries e on e.id = l.entry_id and e.tenant_id = '${TENANT}' and e.status = 'posted'
    where l.account_id = ${account(code)})`;

describe("the posting setup on Postgres", { timeout: 60_000 }, () => {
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

  it("posts revenue to the account of the default row and keeps posted entries when the matrix changes", async () => {
    await expect(
      run(`do $$
declare
  v_invoice uuid;
  v_revenue bigint;
begin
  ${SETUP}
  perform better_supabase.upsert_accounting_account('${TENANT}', '4900', 'Consulting income', 'income');
  perform better_supabase.upsert_accounting_account('${TENANT}', '4910', 'Other income', 'income');
  v_invoice := ${issue};
  perform better_supabase.issue_invoice(v_invoice, '2026-03-02');
  v_revenue := ${credited("4000")};
  if v_revenue <> 10000 then raise exception 'without a setup the role account takes the revenue: %', v_revenue; end if;
  perform better_supabase.upsert_accounting_posting_setup('${TENANT}', null, null, ${account("4900")});
  v_invoice := ${issue};
  perform better_supabase.issue_invoice(v_invoice, '2026-03-02');
  if ${credited("4900")} <> 10000 then raise exception 'the default row takes the revenue: %', ${credited("4900")}; end if;
  if ${credited("4000")} <> 10000 then raise exception 'the role account kept only the first invoice: %', ${credited("4000")}; end if;
  perform better_supabase.upsert_accounting_posting_setup('${TENANT}', null, null, ${account("4910")});
  if ${credited("4900")} <> 10000 then raise exception 'changing the matrix left posted entries alone: %', ${credited("4900")}; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("resolves the most specific row per kind", async () => {
    await expect(
      run(`do $$
declare
  v_a uuid; v_b uuid; v_c uuid; v_d uuid;
begin
  ${SETUP}
  perform better_supabase.upsert_accounting_account('${TENANT}', '4901', 'A', 'income');
  perform better_supabase.upsert_accounting_account('${TENANT}', '4902', 'B', 'income');
  perform better_supabase.upsert_accounting_account('${TENANT}', '4903', 'C', 'income');
  perform better_supabase.upsert_accounting_account('${TENANT}', '4904', 'D', 'income');
  v_a := ${account("4901")}; v_b := ${account("4902")}; v_c := ${account("4903")}; v_d := ${account("4904")};
  perform better_supabase.upsert_accounting_posting_setup('${TENANT}', null, null, v_a, null, v_a);
  perform better_supabase.upsert_accounting_posting_setup('${TENANT}', null, 'consulting', v_b);
  perform better_supabase.upsert_accounting_posting_setup('${TENANT}', 'retail', null, v_c);
  perform better_supabase.upsert_accounting_posting_setup('${TENANT}', 'retail', 'consulting', v_d);
  if better_supabase.accounting_posting_account('${TENANT}', 'x', 'y', 'sales') is distinct from v_a then raise exception 'default'; end if;
  if better_supabase.accounting_posting_account('${TENANT}', 'x', 'consulting', 'sales') is distinct from v_b then raise exception 'product group'; end if;
  if better_supabase.accounting_posting_account('${TENANT}', 'retail', 'y', 'sales') is distinct from v_c then raise exception 'customer group'; end if;
  if better_supabase.accounting_posting_account('${TENANT}', 'retail', 'consulting', 'sales') is distinct from v_d then raise exception 'both'; end if;
  if better_supabase.accounting_posting_account('${TENANT}', 'retail', 'consulting', 'cogs') is distinct from v_a then raise exception 'a kind a row leaves empty falls through'; end if;
  if better_supabase.accounting_posting_account('${TENANT}', 'retail', 'consulting', 'purchase') is not null then raise exception 'no row names a purchase account'; end if;
  perform better_supabase.delete_accounting_posting_setup('${TENANT}', 'retail', 'consulting');
  if better_supabase.accounting_posting_account('${TENANT}', 'retail', 'consulting', 'sales') is distinct from v_b then raise exception 'after delete'; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("lists the combinations that fell back until a row covers them", async () => {
    await expect(
      run(`do $$
declare
  v_gaps jsonb;
begin
  ${SETUP}
  perform better_supabase.upsert_accounting_account('${TENANT}', '4901', 'A', 'income');
  perform better_supabase.accounting_posting_gap('${TENANT}', 'retail', 'travel', 'sales');
  perform better_supabase.accounting_posting_gap('${TENANT}', 'retail', 'travel', 'sales');
  v_gaps := better_supabase.list_accounting_posting_gaps('${TENANT}');
  if jsonb_array_length(v_gaps) <> 1 or v_gaps -> 0 ->> 'uses' <> '2' or v_gaps -> 0 ->> 'productGroup' <> 'travel' then
    raise exception 'gaps %', v_gaps;
  end if;
  perform better_supabase.upsert_accounting_posting_setup('${TENANT}', null, 'travel', ${account("4901")});
  if jsonb_array_length(better_supabase.list_accounting_posting_gaps('${TENANT}')) <> 0 then
    raise exception 'a covered gap leaves the list';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
