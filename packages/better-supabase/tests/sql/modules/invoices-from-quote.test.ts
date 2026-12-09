import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { LiteLayout } from "../../support/lite-layouts.ts";

import { liteLayouts } from "../../support/lite-layouts.ts";
import { renderBlocks } from "../app-columns.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const MEMBER = "33333333-3333-4333-8333-333333333333";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const PGCRYPTO = `
create schema if not exists extensions;
create or replace function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$
  select decode(substr(repeat(md5(random()::text), 8), 1, n * 2), 'hex')
$$;
create or replace function extensions.digest(data text, kind text) returns bytea
language sql immutable as $$
  select sha256(convert_to(data, 'UTF8'))
$$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const BOOT = { timeout: 60_000 };

const NAMES = ["quotes", "invoices"] as const;

const layoutOf = (
  modules: AnyBlocksConfig,
  names: readonly string[] = NAMES,
): LiteLayout => {
  const files = renderBlocks(names, { modules });

  return {
    migrations: [
      ROLES,
      PGCRYPTO,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: files
      .filter((file) => file.kind === "data")
      .map((file) => file.contents),
  };
};

const sqlOf = (modules: AnyBlocksConfig): string =>
  renderBlocks(NAMES, { modules })
    .filter((file) => file.module === "invoices")
    .map((file) => file.contents)
    .join("\n");

const OPT_IN = {
  depositAmount: "deposit_amount",
  discountBps: "discount_bps",
  discountAmount: "discount_amount",
};

// Both tables carry the same line and header columns of the app's.
const SHARED: AnyBlocksConfig = {
  quotes: {
    options: {
      extraColumns: { vat_regime: "text not null default 'standard'" },
      lineExtraColumns: { line_type: "text", uom: "text" },
    },
  },
  invoices: {
    columns: { invoices: OPT_IN },
    options: {
      extraColumns: { vat_regime: "text not null default 'standard'" },
      lineExtraColumns: { line_type: "text", uom: "text" },
    },
  },
};

const accepted = (
  attrs: string,
): string => `v_quote := (better_supabase.create_quote('${TENANT}', '${attrs}'::jsonb,
    '[{"description": "Work", "quantity": 2, "unitAmount": "5000", "taxRateBps": 2100, "fields": {"line_type": "labor", "uom": "hour"}}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.send_quote(v_quote);
  perform better_supabase.decide_quote(v_quote, 'accepted', null, 'Ann');`;

const SHARED_ARCHIVED: AnyBlocksConfig = {
  ...SHARED,
  invoices: {
    ...SHARED["invoices"],
    columns: { invoices: { ...OPT_IN, archivedAt: "archived_at" } },
  },
};

const DEPOSIT_KIND: AnyBlocksConfig = {
  invoices: {
    columns: { invoices: { depositBps: null } },
    options: { depositKind: "deposit" },
    values: { invoices: { kind: { invoice: ["invoice", "deposit"] } } },
  },
};

const LINE_COLUMNS: AnyBlocksConfig = {
  quotes: SHARED["quotes"] ?? {},
  invoices: {
    columns: { invoices: OPT_IN },
    options: {
      lineExtraColumns: {
        discount_kind:
          "text not null default 'none' check (discount_kind in ('none', 'percent', 'fixed'))",
        unit: "text",
      },
      quoteLineValues: { discount_kind: { percentage: "percent" } },
    },
  },
};

describe("invoices from quotes with the app's columns", BOOT, () => {
  it("keeps the document discount on the header and copies the line and header columns", async () => {
    await expect(
      run(
        `do $$
declare
  v_quote uuid;
  v_invoice jsonb;
begin
  ${SERVICE}
  ${accepted('{"title": "Work", "currency": "EUR", "discountBps": 1000, "fields": {"vat_regime": "reverse_charge"}}')}
  v_invoice := better_supabase.invoice_from_quote(v_quote, null);
  if (v_invoice ->> 'discount_bps')::integer <> 1000 or v_invoice ->> 'vat_regime' <> 'reverse_charge'
    or jsonb_array_length(v_invoice -> 'lines') <> 1
    or v_invoice -> 'lines' -> 0 -> 'fields' <> '{"line_type": "labor", "uom": "hour"}'::jsonb
    or (v_invoice ->> 'total')::bigint <> (select total from better_supabase.quotes where id = v_quote) then
    raise exception 'final %', v_invoice;
  end if;
end;
$$;`,
        SHARED,
      ),
    ).resolves.toBeUndefined();
  });

  it("makes a fixed deposit invoice and deducts it from the final one", async () => {
    await expect(
      run(
        `do $$
declare
  v_quote uuid;
  v_deposit jsonb;
  v_final jsonb;
begin
  ${SERVICE}
  ${accepted('{"title": "Work", "currency": "EUR"}')}
  v_deposit := better_supabase.invoice_from_quote(v_quote, null, 6050);
  if v_deposit ->> 'deposit_amount' <> '6050' or (v_deposit ->> 'total')::bigint <> 6050 then
    raise exception 'deposit %', v_deposit;
  end if;
  perform better_supabase.issue_invoice((v_deposit ->> 'id')::uuid, current_date);
  v_final := better_supabase.invoice_from_quote(v_quote, null);
  if (v_final ->> 'total')::bigint <> 12100 - 6050 or v_final ->> 'deposit_amount' is not null then
    raise exception 'final %', v_final;
  end if;
  if better_supabase.invoice_from_quote(v_quote, null) ->> 'id' <> v_final ->> 'id' then
    raise exception 'the final invoice is made once';
  end if;
end;
$$;`,
        SHARED,
      ),
    ).resolves.toBeUndefined();
  });

  it("deducts a deposit on the final invoice's tax basis and skips a credited one", async () => {
    await expect(
      run(
        `do $$
declare
  v_quote uuid;
  v_gross jsonb;
  v_credited jsonb;
  v_final jsonb;
begin
  ${SERVICE}
  ${accepted('{"title": "Work", "currency": "EUR"}')}
  v_gross := better_supabase.invoice_from_quote(v_quote, null, 6050);
  v_credited := better_supabase.invoice_from_quote(v_quote, null, 1210);
  update better_supabase.invoices set prices_include_tax = true where id = (v_gross ->> 'id')::uuid;
  perform better_supabase.issue_invoice((v_gross ->> 'id')::uuid, current_date);
  perform better_supabase.issue_invoice((v_credited ->> 'id')::uuid, current_date);
  update better_supabase.invoices set credited_total = total where id = (v_credited ->> 'id')::uuid;
  v_final := better_supabase.invoice_from_quote(v_quote, null);
  if (select string_agg(unit_amount::text || ':' || tax_rate_bps, ',' order by position)
      from better_supabase.invoice_lines where parent_id = (v_final ->> 'id')::uuid and unit_amount < 0)
    <> '-4132:2100' then
    raise exception 'deductions %', v_final;
  end if;
end;
$$;`,
        SHARED,
      ),
    ).resolves.toBeUndefined();
  });

  it("makes a new final invoice after the first is archived", async () => {
    await expect(
      run(
        `do $$
declare
  v_quote uuid;
  v_first jsonb;
  v_second jsonb;
begin
  ${SERVICE}
  ${accepted('{"title": "Work", "currency": "EUR"}')}
  v_first := better_supabase.invoice_from_quote(v_quote, null);
  update better_supabase.invoices set archived_at = now() where id = (v_first ->> 'id')::uuid;
  v_second := better_supabase.invoice_from_quote(v_quote, null);
  if v_second ->> 'id' = v_first ->> 'id' then
    raise exception 'archived invoice returned';
  end if;
  if better_supabase.invoice_from_quote(v_quote, null) ->> 'id' <> v_second ->> 'id' then
    raise exception 'the final invoice is made once';
  end if;
end;
$$;`,
        SHARED_ARCHIVED,
      ),
    ).resolves.toBeUndefined();
  });

  it("finds deposits by their kind and the quote link", async () => {
    await expect(
      run(
        `do $$
declare
  v_quote uuid;
  v_share jsonb;
  v_fixed jsonb;
  v_final jsonb;
begin
  ${SERVICE}
  alter table better_supabase.invoices drop constraint bsb_invoices_kind_check;
  alter table better_supabase.invoices add constraint bsb_invoices_kind_check check (kind in ('invoice', 'deposit', 'credit_note'));
  ${accepted('{"title": "Work", "currency": "EUR"}')}
  v_share := better_supabase.invoice_from_quote(v_quote, 2000);
  v_fixed := better_supabase.invoice_from_quote(v_quote, null, 1210);
  if (select string_agg(kind, ',') from better_supabase.invoices) <> 'deposit,deposit' or v_share ->> 'kind' <> 'invoice' then
    raise exception 'deposit kinds %', (select jsonb_agg(i) from better_supabase.invoices i);
  end if;
  perform better_supabase.issue_invoice((v_share ->> 'id')::uuid, current_date);
  perform better_supabase.issue_invoice((v_fixed ->> 'id')::uuid, current_date);
  v_final := better_supabase.invoice_from_quote(v_quote, null);
  if (v_final ->> 'total')::bigint <> 12100 - 2420 - 1210 or jsonb_array_length(v_final -> 'lines') <> 3
    or (select kind from better_supabase.invoices where id = (v_final ->> 'id')::uuid) <> 'invoice' then
    raise exception 'final %', v_final;
  end if;
end;
$$;`,
        DEPOSIT_KIND,
      ),
    ).resolves.toBeUndefined();
  });

  it("refuses a deposit amount over the total, or both a share and an amount", async () => {
    for (const call of ["(v_quote, null, 999999)", "(v_quote, 1000, 500)"]) {
      await expect(
        run(
          `do $$
declare
  v_quote uuid;
begin
  ${SERVICE}
  ${accepted('{"title": "Work", "currency": "EUR"}')}
  perform better_supabase.invoice_from_quote${call};
end;
$$;`,
          SHARED,
        ),
      ).rejects.toThrow(/at most the quote's total|a share \(deposit_bps\)/);
    }
  });

  it("refuses a fixed deposit without a column for it, and a member without the create key", async () => {
    await expect(
      run(
        `do $$
declare
  v_quote uuid;
begin
  ${SERVICE}
  ${accepted('{"title": "Work", "currency": "EUR"}')}
  perform better_supabase.invoice_from_quote(v_quote, null, 500);
end;
$$;`,
        {},
      ),
    ).rejects.toThrow(/no deposit amount column/);
    await expect(
      run(
        `do $$
declare
  v_quote uuid;
begin
  ${SERVICE}
  ${accepted('{"title": "Work", "currency": "EUR"}')}
  perform set_config('request.jwt.claims', '{"sub":"${MEMBER}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${MEMBER}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform better_supabase.invoice_from_quote(v_quote, null, 500);
end;
$$;`,
        SHARED,
        `create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select permission <> 'invoices.write' $$;`,
      ),
    ).rejects.toThrow(/no such quote you can invoice/);
  });

  it("carries the line discount kind and unit to the invoice line's fields and its credit note", async () => {
    await expect(
      run(
        `do $$
declare
  v_quote uuid;
  v_invoice jsonb;
  v_id uuid;
  v_credit uuid;
begin
  ${SERVICE}
  v_quote := (better_supabase.create_quote('${TENANT}', '{"title": "Work", "currency": "EUR", "discountBps": 500}'::jsonb,
    '[{"description": "Work", "quantity": 2, "unitAmount": "50000", "taxRateBps": 2100, "discountKind": "percentage", "discountBps": 1000, "unit": "hour"},
      {"description": "Parts", "quantity": 1, "unitAmount": "80000", "taxRateBps": 2100, "discountKind": "fixed", "discountAmount": "10000", "unit": "pcs"},
      {"description": "Fee", "quantity": 1, "unitAmount": "1000", "taxRateBps": 2100}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.send_quote(v_quote);
  perform better_supabase.decide_quote(v_quote, 'accepted', null, 'Ann');
  v_invoice := better_supabase.invoice_from_quote(v_quote, null);
  v_id := (v_invoice ->> 'id')::uuid;
  if (select jsonb_agg(jsonb_build_array(l.discount_kind, l.unit, l.discount_bps, l.discount_amount) order by l.position)
      from better_supabase.invoice_lines l where l.parent_id = v_id)
    <> '[["percent", "hour", 1000, 0], ["fixed", "pcs", 0, 10000], ["none", null, 0, 0]]'::jsonb
    or (v_invoice ->> 'total')::bigint <> (select total from better_supabase.quotes where id = v_quote) then
    raise exception 'lines % total % quote %', (select jsonb_agg(l) from better_supabase.invoice_lines l where l.parent_id = v_id),
      v_invoice ->> 'total', (select total from better_supabase.quotes where id = v_quote);
  end if;
  perform better_supabase.issue_invoice(v_id, current_date);
  v_credit := (better_supabase.credit_invoice(v_id, null, null) ->> 'id')::uuid;
  if (select jsonb_agg(jsonb_build_array(l.discount_kind, l.unit) order by l.position)
      from better_supabase.invoice_lines l where l.parent_id = v_credit)
    <> '[["percent", "hour"], ["fixed", "pcs"], ["none", null]]'::jsonb then
    raise exception 'credit note %', (select jsonb_agg(l) from better_supabase.invoice_lines l where l.parent_id = v_credit);
  end if;
end;
$$;`,
        LINE_COLUMNS,
      ),
    ).resolves.toBeUndefined();
  });

  it("keeps the discount lines and the deposit markers by default", () => {
    const sql = sqlOf({});
    expect(sql).toContain("'description', 'Discount'");
    expect(sql).toContain(`x."deposit_bps" is null and`);
    expect(sql).not.toContain("v_header");
    expect(sqlOf(SHARED)).toContain("v_header := jsonb_build_object(");
    expect(() =>
      sqlOf({ invoices: { options: { depositKind: "deposit" } } }),
    ).toThrow(/depositKind must be one of the values/);
  });
});

// The invoice lines carry a fixed tax, mapped by the app.
const FIXED: AnyBlocksConfig = {
  invoices: { columns: { invoices: OPT_IN, lines: { fixedTax: "fixed_tax" } } },
};

const LINES = `jsonb_build_array(jsonb_build_object('description', 'Work', 'unitAmount', v_work::text, 'taxRateBps', 2100))
      || case when v_plants = 0 then '[]'::jsonb else jsonb_build_array(jsonb_build_object('description', 'Plants', 'unitAmount', v_plants::text, 'taxRateBps', 900)) end`;

const quoted = (header: string, lines: string): string =>
  `v_quote := (better_supabase.create_quote('${TENANT}', ${header}, ${lines}) ->> 'id')::uuid;
  perform better_supabase.send_quote(v_quote);
  perform better_supabase.decide_quote(v_quote, 'accepted', null, 'Ann');
  v_total := (select total from better_supabase.quotes where id = v_quote);`;

const issued = (call: string): string =>
  `v_made := better_supabase.invoice_from_quote(${call});
  perform better_supabase.issue_invoice((v_made ->> 'id')::uuid, current_date);`;

const DECLARE = `declare
  v_quote uuid;
  v_total bigint;
  v_made jsonb;
  v_final jsonb;
  v_deposits bigint;`;

// The final invoice plus every invoice and credit note of the quote before it.
const ADDS_UP = `v_final := better_supabase.invoice_from_quote(v_quote, null);
  select coalesce(sum(case when kind = 'credit_note' then -total else total end), 0) into v_deposits
  from better_supabase.invoices
  where id <> (v_final ->> 'id')::uuid and status <> 'draft'
    and (origin_id = v_quote::text or original_id in (select id from better_supabase.invoices where origin_id = v_quote::text));
  if (v_final ->> 'total')::bigint + v_deposits <> v_total then
    raise exception 'final % and deposits % for a quote of % (%)', v_final ->> 'total', v_deposits, v_total, v_final;
  end if;`;

// One database per layout for the file; each check, after its setup, is
// rolled back.
const db = liteLayouts([
  layoutOf(SHARED),
  layoutOf(SHARED_ARCHIVED),
  layoutOf(DEPOSIT_KIND),
  layoutOf({}),
  layoutOf(LINE_COLUMNS),
  layoutOf(FIXED),
  layoutOf(FIXED, [...NAMES, "tax"]),
]);

const run = (
  check: string,
  modules: AnyBlocksConfig,
  setup = "",
  names: readonly string[] = NAMES,
): Promise<void> => db.run(layoutOf(modules, names), `${setup}\n${check}`);

describe("deposits with a fixed tax per line", BOOT, () => {
  it.each([false, true])(
    "adds the final invoice and its deposits up to the quote's total to the cent with prices including tax %s",
    async (inclusive) => {
      await expect(
        run(
          `do $$
${DECLARE}
  v_inclusive boolean := ${inclusive};
  v_work bigint;
  v_plants bigint;
  v_step integer;
  v_amounts bigint[] := array[1, 33, 1001, 4321];
  v_shares integer[] := array[1, 1234, 3333, 5000];
begin
  ${SERVICE}
    foreach v_work in array array[1, 999, 10001, 123457] loop
      foreach v_plants in array array[0, 7, 4999, 66667] loop
        for v_step in 1..4 loop
          ${quoted("jsonb_build_object('title', 'Work', 'currency', 'EUR', 'pricesIncludeTax', v_inclusive)", LINES)}
          if v_amounts[v_step] <= v_total / 2 then
            ${issued("v_quote, null, v_amounts[v_step]")}
            if (v_made ->> 'total')::bigint <> v_amounts[v_step] then
              raise exception 'a deposit of % charges %: %', v_amounts[v_step], v_made ->> 'total', v_made;
            end if;
          end if;
          ${issued("v_quote, v_shares[v_step]")}
          if (v_made ->> 'total')::bigint <> round(v_total * v_shares[v_step] / 10000.0) then
            raise exception 'a deposit of % bps charges %: %', v_shares[v_step], v_made ->> 'total', v_made;
          end if;
          ${ADDS_UP}
        end loop;
      end loop;
    end loop;
end;
$$;`,
          FIXED,
        ),
      ).resolves.toBeUndefined();
    },
  );

  it("splits a deposit over the rates and deducts it with the tax it charged", async () => {
    await expect(
      run(
        `do $$
${DECLARE}
  v_work bigint := 10000;
  v_plants bigint := 5000;
begin
  ${SERVICE}
  ${quoted('\'{"title": "Work", "currency": "EUR"}\'::jsonb', LINES)}
  ${issued("v_quote, null, 1000")}
  if (select jsonb_agg(jsonb_build_array(unit_amount, tax_rate_bps, fixed_tax) order by position)
      from better_supabase.invoice_lines where parent_id = (v_made ->> 'id')::uuid)
    <> '[[285, 900, 26], [569, 2100, 120]]'::jsonb then
    raise exception 'deposit lines %', (select jsonb_agg(l) from better_supabase.invoice_lines l where parent_id = (v_made ->> 'id')::uuid);
  end if;
  v_final := better_supabase.invoice_from_quote(v_quote, null, null, 'Deposit {identifier} of {date}');
  if (select jsonb_agg(jsonb_build_array(unit_amount, tax_rate_bps, fixed_tax, description) order by position)
      from better_supabase.invoice_lines where parent_id = (v_final ->> 'id')::uuid and unit_amount < 0)
    <> jsonb_build_array(
      jsonb_build_array(-285, 900, -26, 'Deposit ' || (select identifier from better_supabase.invoices where id = (v_made ->> 'id')::uuid) || ' of ' || to_char(current_date, 'YYYY-MM-DD')),
      jsonb_build_array(-569, 2100, -120, 'Deposit ' || (select identifier from better_supabase.invoices where id = (v_made ->> 'id')::uuid) || ' of ' || to_char(current_date, 'YYYY-MM-DD'))) then
    raise exception 'deductions %', (select jsonb_agg(l) from better_supabase.invoice_lines l where parent_id = (v_final ->> 'id')::uuid);
  end if;
  if (v_final ->> 'total')::bigint <> v_total - 1000 then
    raise exception 'final %', v_final;
  end if;
end;
$$;`,
        FIXED,
      ),
    ).resolves.toBeUndefined();
  });

  it("subtracts a partial credit note per rate and skips a fully credited deposit", async () => {
    await expect(
      run(
        `do $$
${DECLARE}
  v_work bigint := 10001;
  v_plants bigint := 4999;
  v_partial jsonb;
begin
  ${SERVICE}
  ${quoted('\'{"title": "Work", "currency": "EUR"}\'::jsonb', LINES)}
  ${issued("v_quote, null, 3001")}
  v_partial := v_made;
  ${issued("v_quote, null, 777")}
  v_made := better_supabase.credit_invoice((v_made ->> 'id')::uuid, null, null);
  perform better_supabase.issue_invoice((v_made ->> 'id')::uuid, current_date);
  v_made := better_supabase.credit_invoice((v_partial ->> 'id')::uuid,
    '[{"description": "Part", "unitAmount": "333", "taxRateBps": 2100}, {"description": "Part", "unitAmount": "111", "taxRateBps": 900}]'::jsonb, null);
  perform better_supabase.issue_invoice((v_made ->> 'id')::uuid, current_date);
  ${ADDS_UP}
  if (select count(*) from better_supabase.invoice_lines where parent_id = (v_final ->> 'id')::uuid and unit_amount < 0) <> 2 then
    raise exception 'only the partly credited deposit comes off, per rate: %',
      (select jsonb_agg(l) from better_supabase.invoice_lines l where parent_id = (v_final ->> 'id')::uuid);
  end if;
end;
$$;`,
        FIXED,
      ),
    ).resolves.toBeUndefined();
  });

  it("keeps the document discount on the header and off the deductions", async () => {
    await expect(
      run(
        `do $$
${DECLARE}
  v_work bigint := 10000;
  v_plants bigint := 5000;
begin
  ${SERVICE}
  ${quoted('\'{"title": "Work", "currency": "EUR", "discountBps": 1000}\'::jsonb', LINES)}
  ${issued("v_quote, null, 2500")}
  ${ADDS_UP}
  if (v_final ->> 'discount_bps')::integer <> 1000
    or exists (select 1 from better_supabase.invoice_lines where parent_id = (v_final ->> 'id')::uuid and description = 'Discount') then
    raise exception 'final %', v_final;
  end if;
end;
$$;`,
        FIXED,
      ),
    ).resolves.toBeUndefined();
  });

  it("refuses deductions that take a rate below zero", async () => {
    await expect(
      run(
        `do $$
${DECLARE}
  v_work bigint := 10000;
  v_plants bigint := 5000;
begin
  ${SERVICE}
  ${quoted('\'{"title": "Work", "currency": "EUR"}\'::jsonb', LINES)}
  ${issued("v_quote, 7000")}
  ${issued("v_quote, 7000")}
  perform better_supabase.invoice_from_quote(v_quote, null);
end;
$$;`,
        FIXED,
      ),
    ).rejects.toThrow(/exceed what the quote charges at a tax rate/);
  });

  it("deducts from the tax lines and writes the fixed tax to them on issue", async () => {
    await expect(
      run(
        `do $$
${DECLARE}
  v_work bigint := 10001;
  v_plants bigint := 4999;
begin
  ${SERVICE}
  ${quoted('\'{"title": "Work", "currency": "EUR", "pricesIncludeTax": true}\'::jsonb', LINES)}
  ${issued("v_quote, null, 3001")}
  if (select jsonb_agg(jsonb_build_array(tax_rate_bps, net, tax, gross) order by tax_rate_bps)
      from better_supabase.invoice_tax_lines where invoice_id = (v_made ->> 'id')::uuid)
    <> (select jsonb_agg(jsonb_build_array(tax_rate_bps, unit_amount - fixed_tax, fixed_tax, unit_amount) order by tax_rate_bps)
      from better_supabase.invoice_lines where parent_id = (v_made ->> 'id')::uuid) then
    raise exception 'tax lines %', (select jsonb_agg(x) from better_supabase.invoice_tax_lines x where invoice_id = (v_made ->> 'id')::uuid);
  end if;
  update better_supabase.invoice_tax_lines set tax = tax + 1, net = net - 1 where invoice_id = (v_made ->> 'id')::uuid and tax_rate_bps = 2100;
  ${ADDS_UP}
  if (select fixed_tax from better_supabase.invoice_lines where parent_id = (v_final ->> 'id')::uuid and unit_amount < 0 and tax_rate_bps = 2100)
    <> -(select tax from better_supabase.invoice_tax_lines where invoice_id = (v_made ->> 'id')::uuid and tax_rate_bps = 2100) then
    raise exception 'the deduction takes the stored tax: %', (select jsonb_agg(l) from better_supabase.invoice_lines l where parent_id = (v_final ->> 'id')::uuid);
  end if;
  perform better_supabase.issue_invoice((v_final ->> 'id')::uuid, current_date);
  if (select sum(gross) from better_supabase.invoice_tax_lines where invoice_id = (v_final ->> 'id')::uuid) <> (v_final ->> 'total')::bigint then
    raise exception 'final tax lines %', (select jsonb_agg(x) from better_supabase.invoice_tax_lines x where invoice_id = (v_final ->> 'id')::uuid);
  end if;
end;
$$;`,
        FIXED,
        "",
        [...NAMES, "tax"],
      ),
    ).resolves.toBeUndefined();
  });

  it("leaves the deposits as they were without the column", () => {
    for (const modules of [{}, SHARED]) {
      const sql = sqlOf(modules);
      expect(sql).not.toContain("fixedTax");
      expect(sql).not.toContain("INVOICE_DEPOSIT_EXCEEDS_RATE");
      expect(sql).toContain("round(y.amount * 10000.0 / (10000 + y.rate))");
    }

    expect(sqlOf(FIXED)).toContain("INVOICE_DEPOSIT_EXCEEDS_RATE");
  });
});
