import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks as render } from "../../../src/sql/render.ts";

const TENANT = "22222222-2222-4222-8222-222222222222";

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

const PARTIAL_CHART = `
  ${SERVICE}
  insert into better_supabase.accounting_accounts (tenant_id, code, name, type, subtype)
  values ('${TENANT}', '1300', 'Debiteuren', 'asset', 'receivable'), ('${TENANT}', '8000', 'Omzet', 'income', 'revenue');
  perform better_supabase.setup_accounting('${TENANT}', 'EUR', null);
  perform better_supabase.open_fiscal_year('${TENANT}', 2026);
  perform better_supabase.set_accounting_account_role('${TENANT}', 'receivable',
    (select id from better_supabase.accounting_accounts where tenant_id = '${TENANT}' and code = '1300'));
  perform better_supabase.set_accounting_account_role('${TENANT}', 'revenue',
    (select id from better_supabase.accounting_accounts where tenant_id = '${TENANT}' and code = '8000'));
`;

const SUSPENSE = `(select r.account_id from better_supabase.accounting_account_roles r
  where r.tenant_id = '${TENANT}' and r.role = 'suspense')`;

const ISSUE_AND_PAY = `
  v_invoice := (better_supabase.create_invoice('${TENANT}', '{"title":"Work","currency":"EUR"}'::jsonb,
    '[{"description":"Work","unitAmount":"10000","currency":"EUR"}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.issue_invoice(v_invoice, '2026-03-02');
  perform better_supabase.record_invoice_payment(v_invoice, 10000, 'EUR', '2026-03-10T12:00:00Z', 'bank', 'pay-1');
`;

const refuses = (call: string, hint: string): string => `
  begin
    ${call};
    raise exception 'expected % to refuse', '${hint}';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint;
    if v_state <> 'BSCFG' or v_hint <> '${hint}' then
      raise exception 'refused with % % (want BSCFG ${hint})', v_state, v_hint;
    end if;
  end;`;

let connection: PgliteConnection | undefined;
let scenario = 0;

async function run(check: string): Promise<void> {
  scenario += 1;

  const tenant = `22222222-2222-4222-8222-${String(scenario).padStart(12, "0")}`;

  await connection?.driver.exec(check.replaceAll(TENANT, tenant));
}

describe("the suspense account on Postgres", { timeout: 60_000 }, () => {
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

  it("gives a Dutch partial chart Kruisposten 1900 and the nl-rgs journals", async () => {
    await expect(
      run(`do $$
declare
  v_journals text[];
begin
  ${PARTIAL_CHART}
  if (select code || ' ' || name from better_supabase.accounting_accounts where id = ${SUSPENSE}) is distinct from '1900 Kruisposten' then
    raise exception 'suspense %', (select code || ' ' || name from better_supabase.accounting_accounts where id = ${SUSPENSE});
  end if;
  select array_agg(code || ':' || type || ':' || name order by code) into v_journals from better_supabase.accounting_journals where tenant_id = '${TENANT}';
  if v_journals <> array['BNK:bank:Bank', 'IK:purchase:Inkoop', 'KAS:cash:Kas', 'MEM:general:Memoriaal', 'VK:sales:Verkoop'] then
    raise exception 'journals %', v_journals;
  end if;
  if (select count(*) from better_supabase.accounting_accounts where tenant_id = '${TENANT}') <> 3 then
    raise exception 'setup touched the chart';
  end if;
  perform better_supabase.setup_accounting('${TENANT}', null, null);
  if (select count(*) from better_supabase.accounting_journals where tenant_id = '${TENANT}') <> 5 then
    raise exception 'a second setup added journals';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("gives an English partial chart Suspense 1900 and the generic journals, keeping a taken code", async () => {
    await expect(
      run(`do $$
declare
  v_journals text[];
begin
  ${SERVICE}
  insert into better_supabase.accounting_accounts (tenant_id, code, name, type, subtype)
  values ('${TENANT}', '1200', 'Accounts receivable', 'asset', 'receivable');
  insert into better_supabase.accounting_settings (tenant_id, functional_currency) values ('${TENANT}', 'EUR');
  insert into better_supabase.accounting_journals (tenant_id, code, name, type) values ('${TENANT}', 'SAL', 'Old', 'general');
  perform better_supabase.setup_accounting('${TENANT}', null, null);
  if (select code || ' ' || name from better_supabase.accounting_accounts where id = ${SUSPENSE}) is distinct from '1900 Suspense' then
    raise exception 'suspense %', (select code || ' ' || name from better_supabase.accounting_accounts where id = ${SUSPENSE});
  end if;
  select array_agg(code || ':' || type || ':' || name order by code) into v_journals from better_supabase.accounting_journals where tenant_id = '${TENANT}';
  if v_journals <> array['BNK:bank:Bank', 'CSH:cash:Cash', 'PUR:purchase:Purchases', 'SAL:general:Old', 'SAL2:sales:Sales'] then
    raise exception 'journals %', v_journals;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("names the defaults after an explicit nl-rgs chart on an imported chart and keeps it", async () => {
    await expect(
      run(`do $$
declare
  v_journals text[];
begin
  ${SERVICE}
  insert into better_supabase.accounting_accounts (tenant_id, code, name, type, subtype)
  values ('${TENANT}', '0130', 'Gebouwen', 'asset', 'fixed_asset'), ('${TENANT}', '8010', 'Opbrengst werkplaats', 'income', 'revenue');
  if better_supabase.setup_accounting('${TENANT}', 'EUR', null, 'nl-rgs') ->> 'chart' <> 'nl-rgs' then
    raise exception 'chart not returned';
  end if;
  if (select code || ' ' || name from better_supabase.accounting_accounts where id = ${SUSPENSE}) is distinct from '1900 Kruisposten' then
    raise exception 'suspense %', (select code || ' ' || name from better_supabase.accounting_accounts where id = ${SUSPENSE});
  end if;
  delete from better_supabase.accounting_journals where tenant_id = '${TENANT}' and code = 'MEM';
  perform better_supabase.ensure_accounting_defaults('${TENANT}');
  select array_agg(code || ':' || name order by code) into v_journals from better_supabase.accounting_journals where tenant_id = '${TENANT}';
  if v_journals <> array['BNK:Bank', 'IK:Inkoop', 'KAS:Kas', 'MEM:Memoriaal', 'VK:Verkoop'] then
    raise exception 'journals %', v_journals;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps an explicit generic chart English on Dutch account names, and seeds nl-rgs into an empty chart", async () => {
    await expect(
      run(`do $$
declare
  v_other uuid := gen_random_uuid();
  v_state text;
begin
  ${SERVICE}
  insert into better_supabase.accounting_accounts (tenant_id, code, name, type, subtype)
  values ('${TENANT}', '1300', 'Debiteuren', 'asset', 'receivable'), ('${TENANT}', '8000', 'Omzet', 'income', 'revenue');
  perform better_supabase.setup_accounting('${TENANT}', 'EUR', null, 'generic');
  if (select name from better_supabase.accounting_accounts where id = ${SUSPENSE}) <> 'Suspense' then raise exception 'not English'; end if;
  if not exists (select 1 from better_supabase.accounting_journals where tenant_id = '${TENANT}' and code = 'SAL') then
    raise exception 'no SAL journal';
  end if;
  perform better_supabase.setup_accounting(v_other, 'EUR', null, 'nl-rgs');
  if (select name from better_supabase.accounting_accounts where tenant_id = v_other and code = '1200') <> 'Debiteuren' then
    raise exception 'nl-rgs not seeded';
  end if;
  begin
    perform better_supabase.setup_accounting(v_other, null, null, 'nl');
    raise exception 'accepted an unknown chart';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
    if v_state <> '22023' then raise exception 'refused with %', v_state; end if;
  end;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("adds suspense to books set up before it was guaranteed, without a free 1900", async () => {
    await expect(
      run(`do $$
begin
  insert into better_supabase.accounting_settings (tenant_id, functional_currency) values ('${TENANT}', 'EUR');
  insert into better_supabase.accounting_accounts (tenant_id, code, name, type) values ('${TENANT}', '1900', 'Other', 'asset');
  perform better_supabase.ensure_accounting_defaults('${TENANT}');
  if (select code from better_supabase.accounting_accounts where id = ${SUSPENSE}) <> '9999' then
    raise exception 'suspense code %', (select code from better_supabase.accounting_accounts where id = ${SUSPENSE});
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("posts a payment to suspense when no account plays bank", async () => {
    await expect(
      run(`do $$
declare
  v_invoice uuid;
  v_suspense bigint;
  v_entry uuid;
begin
  ${PARTIAL_CHART}
  ${ISSUE_AND_PAY}
  select e.id into v_entry from better_supabase.accounting_entries e
  where e.tenant_id = '${TENANT}' and e.source_type = 'invoice_payment' and e.status = 'posted';
  if v_entry is null then raise exception 'the payment did not post'; end if;
  select coalesce(sum(l.debit - l.credit), 0) into v_suspense from better_supabase.accounting_entry_lines l
  where l.entry_id = v_entry and l.account_id = ${SUSPENSE};
  if v_suspense <> 10000 then raise exception 'suspense % (want a 10000 debit)', v_suspense; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("books an exchange difference to suspense when no account plays fx_gain", async () => {
    await expect(
      run(`do $$
declare
  v_invoice uuid;
  v_suspense bigint;
begin
  ${PARTIAL_CHART}
  perform better_supabase.set_accounting_fx_rate('${TENANT}', 'USD', 'EUR', '2026-03-02', 0.92);
  perform better_supabase.set_accounting_fx_rate('${TENANT}', 'USD', 'EUR', '2026-03-10', 0.95);
  v_invoice := (better_supabase.create_invoice('${TENANT}', '{"title":"Work","currency":"USD"}'::jsonb,
    '[{"description":"Work","unitAmount":"10000","currency":"USD"}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.issue_invoice(v_invoice, '2026-03-02');
  perform better_supabase.record_invoice_payment(v_invoice, 10000, 'USD', '2026-03-10T12:00:00Z', 'bank', 'pay-1');
  select coalesce(sum(l.debit - l.credit), 0) into v_suspense from better_supabase.accounting_entry_lines l
  join better_supabase.accounting_entries e on e.id = l.entry_id and e.source_type = 'invoice_payment' and e.status = 'posted'
  where l.account_id = ${SUSPENSE};
  if v_suspense <> 9200 then raise exception 'suspense % (want 9500 bank less a 300 gain)', v_suspense; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps the suspense role and its account", async () => {
    await expect(
      run(`do $$
declare
  v_state text;
  v_hint text;
  v_other uuid;
begin
  ${PARTIAL_CHART}
  ${refuses(`perform better_supabase.set_accounting_account_role('${TENANT}', 'suspense', null)`, "ACCOUNTING_SUSPENSE_REQUIRED")}
  ${refuses(`perform better_supabase.archive_accounting_account(${SUSPENSE}, true)`, "ACCOUNTING_SUSPENSE_REQUIRED")}
  v_other := (better_supabase.upsert_accounting_account('${TENANT}', '2999', 'Kruisposten', 'liability') ->> 'id')::uuid;
  perform better_supabase.set_accounting_account_role('${TENANT}', 'suspense', v_other);
  if ${SUSPENSE} <> v_other then raise exception 'suspense did not move'; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses a payment with BSCFG when no journal of its type is left", async () => {
    await expect(
      run(`do $$
declare
  v_invoice uuid;
  v_state text;
  v_hint text;
begin
  ${PARTIAL_CHART}
  delete from better_supabase.accounting_journals where tenant_id = '${TENANT}' and type = 'bank';
  v_invoice := (better_supabase.create_invoice('${TENANT}', '{"title":"Work","currency":"EUR"}'::jsonb,
    '[{"description":"Work","unitAmount":"10000","currency":"EUR"}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.issue_invoice(v_invoice, '2026-03-02');
  ${refuses(`perform better_supabase.record_invoice_payment(v_invoice, 10000, 'EUR', '2026-03-10T12:00:00Z', 'bank', 'pay-1')`, "ACCOUNTING_JOURNAL_NOT_FOUND")}
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
