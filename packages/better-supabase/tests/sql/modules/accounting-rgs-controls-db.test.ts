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

const role = (name: string): string =>
  `(select account_id from better_supabase.accounting_account_roles where tenant_id = '${TENANT}' and role = '${name}')`;

const account = (code: string): string =>
  `(select id from better_supabase.accounting_accounts where tenant_id = '${TENANT}' and code = '${code}')`;

const journal = (type: string): string =>
  `(select id from better_supabase.accounting_journals where tenant_id = '${TENANT}' and type = '${type}' limit 1)`;

/** An entry in the journal of `type`, from line objects in JSON. */
const entry = (type: string, date: string, lines: string): string =>
  `(better_supabase.upsert_accounting_entry(${journal(type)}, '${date}', '${lines}'::jsonb) ->> 'id')::uuid`;

const simple = (
  type: string,
  date: string,
  debit: string,
  credit: string,
  amount: number,
): string =>
  entry(
    type,
    date,
    `[{"accountCode":"${debit}","debit":"${amount}"},{"accountCode":"${credit}","credit":"${amount}"}]`,
  );

const snapshot = `better_supabase.accounting_control_snapshot('${TENANT}', '2026-01-01', '2026-12-31')`;

const accountRow = (code: string): string =>
  `(select a from jsonb_array_elements(${snapshot} -> 'accounts') a where a ->> 'code' = '${code}')`;

describe(
  "RGS mappings, controls and import reports on Postgres",
  { timeout: 60_000 },
  () => {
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
        ...files
          .filter((file) => file.kind === "schema")
          .map((f) => f.contents),
      ]);

      for (const file of files.filter((each) => each.kind === "data")) {
        await connection.driver.exec(file.contents);
      }

      await connection.driver.exec(ALLOW);
    }, 120_000);

    afterAll(async () => {
      await connection?.close();
    });

    it("sets, replaces, clears and lists RGS codes by account id or code", async () => {
      await expect(
        run(`do $$
declare
  v_list jsonb;
begin
  ${SETUP}
  v_list := better_supabase.set_accounting_rgs_mappings('${TENANT}', jsonb_build_array(
    jsonb_build_object('accountCode', '1000', 'rgsCode', 'BLimBan'),
    jsonb_build_object('accountId', ${account("1200")}, 'rgsCode', 'BVorDeb')));
  if jsonb_array_length(v_list) <> 2 or v_list -> 0 ->> 'accountCode' <> '1000' or v_list -> 0 ->> 'rgsCode' <> 'BLimBan' then
    raise exception 'set %', v_list;
  end if;
  v_list := better_supabase.set_accounting_rgs_mappings('${TENANT}', jsonb_build_array(
    jsonb_build_object('accountCode', '1000', 'rgsCode', 'BLim'),
    jsonb_build_object('accountCode', '1200', 'rgsCode', null)));
  if jsonb_array_length(v_list) <> 1 or v_list -> 0 ->> 'rgsCode' <> 'BLim' then raise exception 'replace and clear %', v_list; end if;
  if better_supabase.list_accounting_rgs_mappings('${TENANT}') <> v_list then raise exception 'list'; end if;
end;
$$;`),
      ).resolves.toBeUndefined();
    });

    it("refuses a malformed code, an unknown account and a non-array, and changes nothing", async () => {
      for (const [mappings, message] of [
        [
          `'[{"accountCode":"1000","rgsCode":"bad code"}]'::jsonb`,
          "RGS code starts",
        ],
        [
          `'[{"accountCode":"nope","rgsCode":"BLim"}]'::jsonb`,
          "account not found",
        ],
        [`'{}'::jsonb`, "mappings is an array"],
        [
          `'[{"accountCode":"1000","rgsCode":"BLim"},{"accountCode":"nope","rgsCode":"BLim"}]'::jsonb`,
          "account not found",
        ],
      ] as const) {
        await expect(
          run(`do $$
begin
  ${SETUP}
  begin
    perform better_supabase.set_accounting_rgs_mappings('${TENANT}', ${mappings});
  exception when others then
    if (select count(*) from better_supabase.accounting_rgs_mappings where tenant_id = '${TENANT}') <> 0 then
      raise exception 'a refused call changed the mapping';
    end if;
    raise;
  end;
end;
$$;`),
        ).rejects.toThrow(message);
      }
    });

    it("drops a mapping with its account", async () => {
      await expect(
        run(`do $$
declare
  v_id uuid;
begin
  ${SETUP}
  perform better_supabase.upsert_accounting_account('${TENANT}', '6100', 'Rent', 'expense');
  perform better_supabase.set_accounting_rgs_mappings('${TENANT}', '[{"accountCode":"6100","rgsCode":"WBed"}]'::jsonb);
  delete from better_supabase.accounting_accounts where tenant_id = '${TENANT}' and code = '6100';
  if (select count(*) from better_supabase.accounting_rgs_mappings where tenant_id = '${TENANT}') <> 0 then raise exception 'orphan mapping'; end if;
end;
$$;`),
      ).resolves.toBeUndefined();
    });

    it("reads accounts with roles, RGS code, use and balance in the snapshot", async () => {
      await expect(
        run(`do $$
declare
  v_row jsonb;
begin
  ${SETUP}
  perform better_supabase.set_accounting_rgs_mappings('${TENANT}', '[{"accountCode":"1000","rgsCode":"BLimBan"}]'::jsonb);
  perform better_supabase.post_accounting_entry(${simple("general", "2026-03-02", "1000", "1900", 700)});
  v_row := ${accountRow("1000")};
  if v_row ->> 'rgsCode' <> 'BLimBan' or v_row ->> 'balance' <> '700' or not (v_row ->> 'used')::boolean or v_row -> 'roles' <> '["bank"]'::jsonb then
    raise exception 'bank %', v_row;
  end if;
  v_row := ${accountRow("1900")};
  if v_row ->> 'balance' <> '-700' or v_row -> 'roles' <> '["suspense"]'::jsonb or v_row -> 'rgsCode' <> 'null'::jsonb then
    raise exception 'suspense %', v_row;
  end if;
  if (${accountRow("1100")} ->> 'used')::boolean then raise exception 'an account without postings is not used'; end if;
  if (${snapshot} -> 'vat') <> 'null'::jsonb then raise exception 'no tax codes, no vat'; end if;
end;
$$;`),
      ).resolves.toBeUndefined();
    });

    it("counts draft entries and lists unbalanced ones", async () => {
      await expect(
        run(`do $$
declare
  v_id uuid;
  v_snapshot jsonb;
begin
  ${SETUP}
  v_id := ${simple("general", "2026-04-01", "1000", "1900", 100)};
  update better_supabase.accounting_entry_lines set credit = 90 where entry_id = v_id and credit > 0;
  v_snapshot := ${snapshot};
  if (v_snapshot ->> 'draftEntries')::integer <> 1 then raise exception 'drafts %', v_snapshot ->> 'draftEntries'; end if;
  if jsonb_array_length(v_snapshot -> 'unbalancedEntries') <> 1
    or v_snapshot -> 'unbalancedEntries' -> 0 ->> 'debit' <> '100' or v_snapshot -> 'unbalancedEntries' -> 0 ->> 'credit' <> '90' then
    raise exception 'unbalanced %', v_snapshot -> 'unbalancedEntries';
  end if;
  if jsonb_array_length((select better_supabase.accounting_control_snapshot('${TENANT}', '2027-01-01', '2027-12-31') -> 'unbalancedEntries')) <> 0 then
    raise exception 'the range limits the list';
  end if;
end;
$$;`),
      ).resolves.toBeUndefined();
    });

    it("lists entries posted after their period closed", async () => {
      await expect(
        run(`do $$
declare
  v_id uuid;
  v_period uuid;
  v_snapshot jsonb;
begin
  ${SETUP}
  v_id := ${simple("general", "2026-02-10", "1000", "1900", 100)};
  perform better_supabase.post_accounting_entry(v_id);
  select id into v_period from better_supabase.accounting_periods where tenant_id = '${TENANT}' and starts_on <= '2026-02-10' and ends_on >= '2026-02-10';
  perform better_supabase.close_accounting_period(v_period);
  if jsonb_array_length(${snapshot} -> 'lateEntries') <> 0 then raise exception 'posted before the close'; end if;
  perform set_config('session_replication_role', 'replica', true);
  update better_supabase.accounting_entries set posted_at = now() + interval '1 day' where id = v_id;
  perform set_config('session_replication_role', 'origin', true);
  v_snapshot := ${snapshot};
  if jsonb_array_length(v_snapshot -> 'lateEntries') <> 1 or v_snapshot -> 'lateEntries' -> 0 ->> 'periodId' <> v_period::text then
    raise exception 'late %', v_snapshot -> 'lateEntries';
  end if;
end;
$$;`),
      ).resolves.toBeUndefined();
    });

    it("reconciles the tax report with the movement of the tax accounts", async () => {
      await expect(
        run(`do $$
declare
  v_code uuid;
  v_entry uuid;
  v_vat jsonb;
begin
  ${SETUP}
  v_code := (better_supabase.upsert_tax_code('${TENANT}',
    jsonb_build_object('code', 'VAT21', 'name', 'VAT 21%', 'type', 'sales', 'rateBps', 2100, 'salesAccountId', ${role("tax_payable")}, 'returnBoxes', jsonb_build_array('1a'))) ->> 'id')::uuid;
  v_entry := (better_supabase.upsert_accounting_entry(${journal("sales")}, '2026-05-04', jsonb_build_array(
    jsonb_build_object('accountCode', '1200', 'debit', '12100'),
    jsonb_build_object('accountCode', '4000', 'credit', '10000', 'taxCodeId', v_code),
    jsonb_build_object('accountCode', '2100', 'credit', '2100', 'taxCodeId', v_code))) ->> 'id')::uuid;
  perform better_supabase.post_accounting_entry(v_entry);
  v_vat := ${snapshot} -> 'vat';
  if v_vat ->> 'reportNetTax' <> '2100' or v_vat ->> 'ledgerNetTax' <> '2100' then raise exception 'reconciled %', v_vat; end if;
  perform set_config('session_replication_role', 'replica', true);
  update better_supabase.accounting_entry_lines set credit = 2000
    where entry_id = v_entry and account_id = ${account("2100")};
  perform set_config('session_replication_role', 'origin', true);
  v_vat := ${snapshot} -> 'vat';
  if v_vat ->> 'reportNetTax' <> '2000' or v_vat ->> 'ledgerNetTax' <> '2000' then raise exception 'follows the ledger %', v_vat; end if;
  perform better_supabase.post_accounting_entry(${simple("bank", "2026-05-20", "2100", "1000", 500)});
  if (${snapshot} -> 'vat' ->> 'ledgerNetTax') <> '2000' then raise exception 'a bank journal payment is left out %', ${snapshot} -> 'vat'; end if;
  perform better_supabase.post_accounting_entry(${simple("general", "2026-05-21", "2100", "1900", 300)});
  if (${snapshot} -> 'vat' ->> 'ledgerNetTax') <> '1700' or (${snapshot} -> 'vat' ->> 'reportNetTax') <> '2000' then
    raise exception 'a manual posting shows as a difference %', ${snapshot} -> 'vat';
  end if;
end;
$$;`),
      ).resolves.toBeUndefined();
    });

    it("saves import reports and lists them by date", async () => {
      await expect(
        run(`do $$
declare
  v_row jsonb;
  v_list jsonb;
begin
  ${SETUP}
  v_row := better_supabase.save_accounting_import_report('${TENANT}', '2026-11-03', ' bank ',
    '[{"transactionId":"t1","entryId":"e1","ruleId":"r1"}]'::jsonb,
    '[{"transactionId":"t2","reason":"NO_RULE_MATCHED"}]'::jsonb);
  if v_row ->> 'source' <> 'bank' or v_row ->> 'reportDate' <> '2026-11-03' then raise exception 'saved %', v_row; end if;
  perform better_supabase.save_accounting_import_report('${TENANT}', '2026-11-04', 'bank', '[]'::jsonb, '[{"transactionId":"t3","reason":"PERIOD_LOCKED"}]'::jsonb);
  v_list := better_supabase.list_accounting_import_reports('${TENANT}');
  if jsonb_array_length(v_list) <> 2 or v_list -> 0 ->> 'reportDate' <> '2026-11-04' then raise exception 'order %', v_list; end if;
  if jsonb_array_length(better_supabase.list_accounting_import_reports('${TENANT}', '2026-11-03', '2026-11-03')) <> 1 then raise exception 'range'; end if;
end;
$$;`),
      ).resolves.toBeUndefined();
    });

    it("refuses an empty report and an unknown shape", async () => {
      for (const [args, message] of [
        [
          `'2026-11-03', 'bank', '[]'::jsonb, '[]'::jsonb`,
          "at least one transaction",
        ],
        [`'2026-11-03', 'bank', '{}'::jsonb, '[]'::jsonb`, "arrays"],
        [`'2026-11-03', ' ', '[1]'::jsonb, '[]'::jsonb`, "a source"],
      ] as const) {
        await expect(
          run(`do $$
begin
  ${SETUP}
  perform better_supabase.save_accounting_import_report('${TENANT}', ${args});
end;
$$;`),
        ).rejects.toThrow(message);
      }
    });

    it("tells which source ids already have an entry, reversed ones included", async () => {
      await expect(
        run(`do $$
declare
  v_a uuid;
  v_found jsonb;
begin
  ${SETUP}
  v_a := (better_supabase.upsert_accounting_entry(${journal("bank")}, '2026-11-03',
    '[{"accountCode":"1000","debit":"10"},{"accountCode":"1900","credit":"10"}]'::jsonb, null, 't-1', 'bank_import', 't-1') ->> 'id')::uuid;
  perform better_supabase.post_accounting_entry(v_a);
  perform better_supabase.reverse_accounting_entry(v_a, '2026-11-04');
  perform better_supabase.upsert_accounting_entry(${journal("bank")}, '2026-11-03',
    '[{"accountCode":"1000","debit":"10"},{"accountCode":"1900","credit":"10"}]'::jsonb, null, 't-2', 'other', 't-2');
  v_found := better_supabase.accounting_imported_sources('${TENANT}', 'bank_import', '["t-1","t-2","t-3"]'::jsonb);
  if v_found <> '["t-1"]'::jsonb then raise exception 'found %', v_found; end if;
end;
$$;`),
      ).resolves.toBeUndefined();
    });
  },
);
